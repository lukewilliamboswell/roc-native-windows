//! Windowless Media Engine playback. Only the grant registration points at
//! this constructor. Neither the dispatcher nor the compositor links MF.
use super::{Controls, Driver, Fit, Layer, Seek, Status};
use crate::effects::FileSlice;
use std::ffi::c_void;
use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering};
use windows::Win32::Foundation::{E_FAIL, RECT};
use windows::Win32::Graphics::Direct3D11::ID3D11Multithread;
use windows::Win32::Graphics::DirectComposition::IDCompositionDevice;
use windows::Win32::Media::MediaFoundation::*;
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
use windows_core::{BSTR, HRESULT, IUnknown, Interface, Result, implement};
use windows_sys::Win32::System::LibraryLoader::{
    GetProcAddress, LOAD_LIBRARY_SEARCH_SYSTEM32, LoadLibraryExW,
};
use windows_sys::core::w;

type Startup = unsafe extern "system" fn(u32, u32) -> HRESULT;
type Shutdown = unsafe extern "system" fn() -> HRESULT;
type Attributes = unsafe extern "system" fn(*mut *mut c_void, u32) -> HRESULT;
type DeviceManager = unsafe extern "system" fn(*mut u32, *mut *mut c_void) -> HRESULT;
type ByteStream = unsafe extern "system" fn(*mut c_void, *mut *mut c_void) -> HRESULT;

struct Foundation {
    shutdown: Shutdown,
    attributes: Attributes,
    manager: DeviceManager,
    stream: ByteStream,
}

impl Foundation {
    fn start() -> Result<Self> {
        static LIBRARIES: std::sync::OnceLock<Option<usize>> = std::sync::OnceLock::new();
        // SAFETY: These System32 modules stay loaded for the process lifetime.
        // Resolve only exports with the corresponding SDK signatures.
        unsafe {
            let module = LIBRARIES
                .get_or_init(|| {
                    let platform = LoadLibraryExW(
                        w!("mfplat.dll"),
                        std::ptr::null_mut(),
                        LOAD_LIBRARY_SEARCH_SYSTEM32,
                    );
                    let mf = LoadLibraryExW(
                        w!("mf.dll"),
                        std::ptr::null_mut(),
                        LOAD_LIBRARY_SEARCH_SYSTEM32,
                    );
                    (!platform.is_null() && !mf.is_null()).then_some(platform as usize)
                })
                .ok_or(E_FAIL)? as *mut c_void;
            macro_rules! export {
                ($name:literal, $ty:ty) => {{
                    let proc = GetProcAddress(module, $name.as_ptr().cast()).ok_or(E_FAIL)?;
                    std::mem::transmute::<unsafe extern "system" fn() -> isize, $ty>(proc)
                }};
            }
            let startup = export!(c"MFStartup", Startup);
            let shutdown = export!(c"MFShutdown", Shutdown);
            let attributes = export!(c"MFCreateAttributes", Attributes);
            let manager = export!(c"MFCreateDXGIDeviceManager", DeviceManager);
            let stream = export!(c"MFCreateMFByteStreamOnStream", ByteStream);
            startup(MF_VERSION, MFSTARTUP_FULL).ok()?;
            Ok(Self {
                shutdown,
                attributes,
                manager,
                stream,
            })
        }
    }
}

impl Drop for Foundation {
    fn drop(&mut self) {
        // SAFETY: Balance the one successful startup on this thread.
        unsafe {
            let _ = (self.shutdown)();
        }
    }
}

#[implement(IMFMediaEngineNotify)]
struct Callback {
    error: Arc<AtomicU32>,
}

impl IMFMediaEngineNotify_Impl for Callback_Impl {
    fn EventNotify(&self, event: u32, code: usize, _: u32) -> Result<()> {
        if event == MF_MEDIA_ENGINE_EVENT_ERROR.0 as u32 {
            self.error.store((code as u32).max(1), Ordering::Release);
        }
        Ok(())
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct Target {
    bounds: (u32, u32),
    natural: (u32, u32),
    fit: Fit,
}

struct Player {
    engine: IMFMediaEngineEx,
    dcomp: IDCompositionDevice,
    error: Arc<AtomicU32>,
    controls: Option<Controls>,
    target: Option<Target>,
    surface: Option<IUnknown>,
    follow_up: bool,
    _foundation: Foundation,
}

impl Drop for Player {
    fn drop(&mut self) {
        // SAFETY: No further calls are made to the engine after shutdown.
        unsafe {
            let _ = self.engine.Shutdown();
        }
    }
}

pub(super) fn open(input: FileSlice) -> Result<Box<dyn Driver>> {
    let (device, dcomp) = crate::scene::compositor::video_devices().ok_or(E_FAIL)?;
    let foundation = Foundation::start()?;
    let error = Arc::new(AtomicU32::new(0));
    let callback: IMFMediaEngineNotify = Callback {
        error: error.clone(),
    }
    .into();
    let name = BSTR::from(format!("clip.{}", input.extension()));
    let stream = input.into_media_stream();
    // SAFETY: The UI thread owns the COM interfaces and uses the same
    // protected D3D11 device as DirectComposition. Successful MFCreate calls
    // transfer one owned reference into the corresponding interface.
    unsafe {
        let protected: ID3D11Multithread = device.cast()?;
        let _ = protected.SetMultithreadProtected(true);
        let mut token = 0;
        let mut raw = std::ptr::null_mut();
        (foundation.manager)(&mut token, &mut raw).ok()?;
        let manager = IMFDXGIDeviceManager::from_raw(raw);
        manager.ResetDevice(&device, token)?;
        (foundation.attributes)(&mut raw, 2).ok()?;
        let attrs = IMFAttributes::from_raw(raw);
        attrs.SetUnknown(&MF_MEDIA_ENGINE_CALLBACK, &callback)?;
        attrs.SetUnknown(&MF_MEDIA_ENGINE_DXGI_MANAGER, &manager)?;
        (foundation.stream)(stream.as_raw(), &mut raw).ok()?;
        let bytes = IMFByteStream::from_raw(raw);
        let factory: IMFMediaEngineClassFactory =
            CoCreateInstance(&CLSID_MFMediaEngineClassFactory, None, CLSCTX_INPROC_SERVER)?;
        let engine: IMFMediaEngineEx = factory.CreateInstance(0, &attrs)?.cast()?;
        let player = Player {
            engine,
            dcomp,
            error,
            _foundation: foundation,
            controls: None,
            surface: None,
            follow_up: false,
            target: None,
        };
        player.engine.SetMuted(true)?;
        player.engine.EnableWindowlessSwapchainMode(true)?;
        // Setting the byte stream starts the load. An explicit Load() would
        // discard the stream and reinterpret the format hint as a path.
        player.engine.SetSourceFromByteStream(&bytes, &name)?;

        Ok(Box::new(player))
    }
}

fn crop(
    (width, height): (u32, u32),
    natural: (u32, u32),
    fit: Fit,
) -> (MFVideoNormalizedRect, RECT) {
    let mut source = MFVideoNormalizedRect {
        left: 0.0,
        top: 0.0,
        right: 1.0,
        bottom: 1.0,
    };
    let mut dst = RECT {
        left: 0,
        top: 0,
        right: width as i32,
        bottom: height as i32,
    };
    let ratio = (natural.0 as f32 / natural.1 as f32) / (width as f32 / height as f32);
    match fit {
        Fit::Cover if ratio > 1.0 => {
            source.left = (1.0 - 1.0 / ratio) * 0.5;
            source.right = 1.0 - source.left;
        }
        Fit::Cover => {
            source.top = (1.0 - ratio) * 0.5;
            source.bottom = 1.0 - source.top;
        }
        Fit::Contain if ratio > 1.0 => {
            dst.top = ((height as f32 - height as f32 / ratio) * 0.5) as i32;
            dst.bottom -= dst.top;
        }
        Fit::Contain => {
            dst.left = ((width as f32 - width as f32 * ratio) * 0.5) as i32;
            dst.right -= dst.left;
        }
        Fit::Fill => {}
    }
    (source, dst)
}

impl Driver for Player {
    fn pending(&self) -> bool {
        // SAFETY: This is the UI thread and the engine is still live.
        self.follow_up || unsafe { self.engine.IsSeeking().as_bool() }
    }

    fn poll(&mut self, controls: Controls) -> Result<Status> {
        let failure = self.error.load(Ordering::Acquire);
        if failure != 0 {
            return Ok(Status::new(match failure {
                4 => "unsupported",
                5 => "protected",
                _ => "decode",
            }));
        }
        // SAFETY: Engine calls remain on the owning UI thread. Output pointers
        // refer to initialized locals, valid until their getters return.
        unsafe {
            let engine = &self.engine;
            if engine.GetReadyState() < 2 {
                return Ok(Status::new("loading"));
            }
            let mut width = 0;
            let mut height = 0;
            engine.GetNativeVideoSize(Some(&mut width), Some(&mut height))?;
            if width == 0 || height == 0 {
                return Ok(Status::new("unsupported"));
            }
            let duration = (engine.GetDuration() * 1000.0).round() as u64;
            self.follow_up = false;
            if self.controls != Some(controls) {
                let prev = self.controls;
                if prev.is_none_or(|old| old.volume != controls.volume) {
                    engine.SetVolume(controls.volume)?;
                }
                if prev.is_none_or(|old| old.muted != controls.muted) {
                    engine.SetMuted(controls.muted)?;
                }
                if prev.is_none_or(|old| old.rate != controls.rate) {
                    engine.SetPlaybackRate(controls.rate)?;
                }
                if prev.is_none_or(|old| old.playing != controls.playing) && !controls.playing {
                    engine.Pause()?;
                }
                let seek = prev.is_none_or(|old| old.seek != controls.seek);
                if seek {
                    // A paused seek or frame step may settle after the command
                    // returns. Poll once more even when the clock is stopped.
                    self.follow_up = true;
                    match controls.seek {
                        Seek::None => {}
                        Seek::Position(_, ms) => {
                            engine.SetCurrentTime(ms.min(duration) as f64 / 1000.0)?
                        }
                        Seek::Step(_, forward) if !controls.playing => engine.FrameStep(forward)?,
                        Seek::Step(..) => {}
                    }
                }
                if controls.playing && (prev.is_none_or(|old| !old.playing) || seek) {
                    engine.Play()?;
                }
                self.controls = Some(controls);
            }
            let state = if engine.IsEnded().as_bool() {
                "ended"
            } else if engine.IsPaused().as_bool() {
                "paused"
            } else {
                "playing"
            };
            let position = (engine.GetCurrentTime() * 1000.0).round() as u64;
            Ok(Status {
                state,
                position,
                duration,
                width,
                height,
            })
        }
    }

    fn layer(&mut self, bounds: (u32, u32), status: Status, fit: Fit) -> Result<Layer> {
        let natural = (status.width, status.height);
        let key = Target {
            bounds,
            natural,
            fit,
        };
        let (src, dst) = crop(bounds, natural, fit);
        // SAFETY: Layout has positive dimensions. The swap-chain handle
        // returned by Media Engine is passed to our shared composition device.
        unsafe {
            if self.target != Some(key) {
                // The windowless swap chain uses the destination extent.
                // Position the visual in the parent only once, in DirectComposition.
                let dst = RECT {
                    right: dst.right - dst.left,
                    bottom: dst.bottom - dst.top,
                    ..RECT::default()
                };
                self.engine
                    .UpdateVideoStream(Some(&src), Some(&dst), None)?;
                self.target = Some(key);
            }
            if self.surface.is_none() {
                use std::os::windows::io::{FromRawHandle, OwnedHandle};
                let handle = self.engine.GetVideoSwapchainHandle()?;
                // The call gives us our own handle. DirectComposition holds
                // a separate reference after CreateSurfaceFromHandle.
                let _owned = OwnedHandle::from_raw_handle(handle.0);
                self.surface = Some(self.dcomp.CreateSurfaceFromHandle(handle)?);
            }
        }
        Ok(Layer {
            surface: self.surface.as_ref().unwrap().clone(),
            offset: (dst.left, dst.top),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fit_modes_center_the_picture_or_crop_the_source() {
        let (src, dst) = crop((400, 400), (800, 400), Fit::Contain);
        assert_eq!((src.left, src.right), (0.0, 1.0));
        assert_eq!((dst.top, dst.bottom), (100, 300));
        let (_, dst) = crop((400, 400), (400, 800), Fit::Contain);
        assert_eq!((dst.left, dst.right), (100, 300));
        let (src, dst) = crop((400, 400), (400, 800), Fit::Cover);
        assert_eq!((src.top, src.bottom), (0.25, 0.75));
        assert_eq!((dst.top, dst.bottom), (0, 400));
        let (src, dst) = crop((400, 400), (800, 400), Fit::Fill);
        assert_eq!((src.left, src.right), (0.0, 1.0));
        assert_eq!((dst.top, dst.bottom), (0, 400));
    }
}
