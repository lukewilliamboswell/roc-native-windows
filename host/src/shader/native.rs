use super::worker::Worker;

use crate::Result;
use crate::controls::picture::Picture;
use crate::raster::Pixels;
use crate::win32::wide;
use crate::wire::{Key, Kind, Tree};
use std::cell::{Cell, RefCell};
use std::collections::BTreeSet;
use std::path::Path;
use std::path::PathBuf;
use std::sync::Arc;
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows_sys::Win32::UI::WindowsAndMessaging::*;

const SUBCLASS: usize = 0x5348_4452;

thread_local! {
    static BACKEND: Cell<Option<Backend>> = const { Cell::new(None) };
    static RENDERER: RefCell<Option<Worker>> = const { RefCell::new(None) };
    static PENDING_SUBMIT: RefCell<BTreeSet<u64>> = const { RefCell::new(BTreeSet::new()) };
    static NEXT_SURFACE: Cell<u64> = const { Cell::new(1) };
    static DRIVEN: Cell<bool> = const { Cell::new(false) };
}

#[derive(Clone, Copy)]
struct Backend {
    attach: fn(HWND) -> Result<Box<dyn ShaderView>>,
    backdrop: fn() -> Result<Box<dyn BackdropBake>>,
    ready: fn() -> bool,
    shutdown: fn(),
}

pub(crate) trait ShaderView {
    fn set_inputs(&mut self, inputs: Inputs);
    fn set_background(&mut self, color: u32);
    fn set_size(&mut self, width: i32, height: i32);
    fn poll(&mut self, root: HWND);
    fn status(&self) -> &'static str;
    fn pixel(&self, x: u32, y: u32) -> Result<[u8; 3]>;
}

/// A window's shader backdrop, baked on the Direct3D worker once per
/// size, scheme or parameter change rather than every frame.
pub(crate) trait BackdropBake {
    fn set_inputs(&mut self, inputs: Inputs);
    /// The window's client size in pixels; zero while minimized.
    fn set_size(&mut self, width: i32, height: i32);
    /// Submit a pending bake and collect a finished one: `Some(Some(..))`
    /// for new pixels, `Some(None)` when baking failed and the solid
    /// ground should show.
    fn poll(&mut self) -> Option<Option<Arc<Pixels>>>;
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_direct3d() -> u8 {
    crate::raster::register_codecs();
    BACKEND.set(Some(Backend {
        attach: |hwnd| Ok(Box::new(NativeShaderView::attach(hwnd)?)),
        backdrop: || Ok(Box::new(NativeBackdrop::new()?)),
        ready: || {
            PENDING_SUBMIT.with_borrow(BTreeSet::is_empty)
                && RENDERER.with_borrow(|worker| worker.as_ref().is_none_or(Worker::idle))
        },
        shutdown: || {
            PENDING_SUBMIT.with_borrow_mut(BTreeSet::clear);
            drop(RENDERER.with_borrow_mut(Option::take));
        },
    }));
    0
}

/// Register the Direct3D backend on this test thread, as
/// `Win.Features.direct3d!` does for an app.
#[cfg(test)]
pub(crate) fn register_for_tests() {
    roc_windows_register_direct3d();
}

pub(crate) fn attach(hwnd: HWND) -> Result<Box<dyn ShaderView>> {
    let backend = BACKEND
        .get()
        .ok_or("shader views require Win.Features.direct3d!")?;
    (backend.attach)(hwnd)
}

/// Start a shader backdrop for a window.
pub(crate) fn backdrop() -> Result<Box<dyn BackdropBake>> {
    let backend = BACKEND
        .get()
        .ok_or("a shader backdrop requires Win.Features.direct3d!")?;
    (backend.backdrop)()
}

pub(crate) fn configure(driven: bool) {
    DRIVEN.set(driven);
}

pub(crate) fn ready() -> bool {
    BACKEND.get().is_none_or(|backend| (backend.ready)())
}

pub(crate) fn shutdown() {
    if let Some(backend) = BACKEND.get() {
        (backend.shutdown)();
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) struct FrameSize {
    pub(super) width: u32,
    pub(super) height: u32,
}

impl FrameSize {
    fn checked(width: i32, height: i32) -> Result<Self> {
        let width = u32::try_from(width).map_err(|_| "negative shader view width")?;
        let height = u32::try_from(height).map_err(|_| "negative shader view height")?;
        if width == 0
            || height == 0
            || width > 4096
            || height > 4096
            || u64::from(width) * u64::from(height) > 8_388_608
        {
            return Err("shader view frame must fit 4096 pixels per edge and 8 Mi pixels".into());
        }
        Ok(Self { width, height })
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) enum Sampling {
    Nearest,
    Linear,
}

#[derive(Clone)]
pub(super) enum Source {
    NoTexture,
    Waiting,
    Asset(String),
    Raster(Arc<Pixels>),
}

impl PartialEq for Source {
    fn eq(&self, other: &Self) -> bool {
        match (self, other) {
            (Self::NoTexture, Self::NoTexture) | (Self::Waiting, Self::Waiting) => true,
            (Self::Asset(left), Self::Asset(right)) => left == right,
            (Self::Raster(left), Self::Raster(right)) => Arc::ptr_eq(left, right),
            _ => false,
        }
    }
}

#[derive(Clone, PartialEq)]
pub(crate) struct Inputs {
    pub(super) assets: PathBuf,
    pub(super) shader: String,
    pub(super) parameters: String,
    pub(super) sampling: Sampling,
    pub(super) sources: [Source; 2],
    /// Values the host supplies for constants the shader declares and the
    /// app does not set, such as a backdrop's size.
    pub(super) builtins: Vec<(&'static str, f32)>,
}

impl Inputs {
    pub(crate) fn read(
        assets: &Path,
        tree: &Tree,
        key: Key,
        raster: impl Fn(Key) -> Option<Arc<Pixels>>,
    ) -> Self {
        let node = tree.node(key);
        let sources = std::array::from_fn(|slot| {
            let attribute = if slot == 0 {
                "texture"
            } else {
                "second-texture"
            };
            match node.attr(attribute).unwrap_or("") {
                "raster" => node
                    .children
                    .iter()
                    .copied()
                    .find(|&child| {
                        let child = tree.node(child);
                        matches!(&child.kind, Kind::Element(tag) if tag == "ui-shader-raster")
                            && child.attr("slot") == Some(if slot == 0 { "0" } else { "1" })
                    })
                    .and_then(&raster)
                    .map_or(Source::Waiting, Source::Raster),
                encoded => encoded
                    .strip_prefix("asset:")
                    .map_or(Source::NoTexture, |path| Source::Asset(path.into())),
            }
        });
        Self {
            assets: assets.to_owned(),
            shader: node.attr("shader").unwrap_or("").into(),
            parameters: node.attr("parameters").unwrap_or("").into(),
            sampling: if node.attr("sampling") == Some("nearest") {
                Sampling::Nearest
            } else {
                Sampling::Linear
            },
            sources,
            builtins: Vec::new(),
        }
    }

    /// A backdrop's inputs: the packaged shader with its app parameters
    /// and no textures. `dark` and `scale` (DPI over 96) join the size
    /// constants each bake adds.
    pub(crate) fn backdrop(
        assets: &Path,
        shader: &str,
        parameters: &str,
        dark: bool,
        scale: f32,
    ) -> Self {
        Self {
            assets: assets.to_owned(),
            shader: shader.into(),
            parameters: parameters.into(),
            sampling: Sampling::Linear,
            sources: [Source::NoTexture, Source::NoTexture],
            builtins: vec![("dark", f32::from(u8::from(dark))), ("scale", scale)],
        }
    }
}

#[derive(Clone)]
pub(super) struct Snapshot {
    pub(super) revision: u64,
    pub(super) size: FrameSize,
    pub(super) inputs: Inputs,
}

impl std::ops::Deref for Snapshot {
    type Target = Inputs;
    fn deref(&self) -> &Inputs {
        &self.inputs
    }
}

#[derive(Default)]
pub(super) enum Display {
    #[default]
    Pending,
    Rendered(Arc<Pixels>),
    Failed(String, Option<Arc<Pixels>>),
}

impl Display {
    fn status(&self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::Rendered(_) => "rendered",
            Self::Failed(_, Some(_)) => "fallback",
            Self::Failed(_, None) => "error",
        }
    }

    fn pixels(&self) -> Option<&Arc<Pixels>> {
        match self {
            Self::Rendered(pixels) | Self::Failed(_, Some(pixels)) => Some(pixels),
            _ => None,
        }
    }
}

/// What the paint subclass reads: the committed display and the palette
/// background the placeholder fills with.
#[derive(Default)]
struct Painted {
    display: RefCell<Display>,
    background: Cell<Option<u32>>,
}

struct NativeShaderView {
    hwnd: HWND,
    id: u64,
    display: Box<Painted>,
    /// New inputs are rendering while the last frame stays on screen.
    stale: bool,
    picture: Picture,
    wanted: Option<Inputs>,
    size: Option<FrameSize>,
    revision: u64,
    sent: Option<(FrameSize, Inputs)>,
    awaiting_frame: bool,
}

impl NativeShaderView {
    fn attach(hwnd: HWND) -> Result<Self> {
        let id = NEXT_SURFACE.with(|next| {
            let current = next.get();
            next.set(
                current
                    .checked_add(1)
                    .ok_or("shader surface identifiers exhausted")?,
            );
            Ok::<_, String>(current)
        })?;
        let picture = Picture::new(hwnd)?;
        let display = Box::new(Painted::default());
        // SAFETY: Box keeps the paint data stable until this HWND stops
        // using the subclass. No worker accesses this pointer.
        let address = std::ptr::from_ref(display.as_ref()) as usize;
        if unsafe { SetWindowSubclass(hwnd, Some(paint), SUBCLASS, address) } == 0 {
            return Err("could not install the shader view renderer".into());
        }
        Ok(Self {
            hwnd,
            id,
            display,
            stale: false,
            picture,
            wanted: None,
            size: None,
            revision: 0,
            sent: None,
            awaiting_frame: false,
        })
    }
}

impl ShaderView for NativeShaderView {
    fn set_inputs(&mut self, wanted: Inputs) {
        let sources_changed = self
            .wanted
            .as_ref()
            .is_some_and(|previous| previous.sources != wanted.sources);
        self.wanted = Some(wanted);
        if sources_changed {
            // Keep the last frame on screen until the new one is ready;
            // the status still reports pending until it commits.
            if self.display.display.borrow().pixels().is_some() {
                self.stale = true;
            } else {
                if self.sent.take().is_some() {
                    self.awaiting_frame = false;
                    self.retire();
                }
                self.publish(Display::Pending);
            }
        }
        self.sync_pending();
    }

    fn set_background(&mut self, color: u32) {
        if self.display.background.replace(Some(color)) != Some(color)
            && self.display.display.borrow().pixels().is_none()
        {
            crate::native::invalidate(self.hwnd, false);
        }
        self.picture.set_background(color);
    }

    fn set_size(&mut self, width: i32, height: i32) {
        if width == 0 || height == 0 {
            self.size = None;
            if self.sent.take().is_some() {
                self.awaiting_frame = false;
                self.retire();
            }
            self.sync_pending();
            return;
        }
        match FrameSize::checked(width, height) {
            Ok(size) => {
                self.size = Some(size);
                self.sync_pending();
            }
            Err(error) => {
                self.size = None;
                if self.sent.take().is_some() {
                    self.awaiting_frame = false;
                    self.retire();
                }
                self.publish(Display::Failed(error, None));
                self.sync_pending();
            }
        }
    }

    fn poll(&mut self, root: HWND) {
        PENDING_SUBMIT.with_borrow_mut(|pending| {
            pending.remove(&self.id);
        });
        let visible =
            DRIVEN.get() || unsafe { IsWindowVisible(self.hwnd) != 0 && IsIconic(root) == 0 };
        if !visible || self.size.is_none() {
            if self.sent.take().is_some() {
                self.awaiting_frame = false;
                self.retire();
            }
            return;
        }
        let (Some(size), Some(inputs)) = (self.size, self.wanted.as_ref()) else {
            return;
        };
        if self.needs_submit() {
            self.revision = self.revision.wrapping_add(1);
            let cloned = inputs.clone();
            let request = Snapshot {
                revision: self.revision,
                size,
                inputs: cloned.clone(),
            };
            let result = RENDERER.with_borrow_mut(|worker| {
                if worker.is_none() {
                    *worker = Some(Worker::start()?);
                }
                worker.as_ref().unwrap().submit(self.id, request);
                Ok::<_, String>(())
            });
            self.sent = Some((size, cloned));
            if let Err(error) = result {
                self.awaiting_frame = false;
                self.publish(Display::Failed(error, None));
            } else {
                self.awaiting_frame = true;
            }
        }
        if !self.awaiting_frame {
            return;
        }
        let frame =
            RENDERER.with_borrow(|worker| worker.as_ref().and_then(|worker| worker.frame(self.id)));
        if let Some((revision, display)) = frame
            && revision == self.revision
        {
            self.awaiting_frame = false;
            self.publish(display);
        }
    }

    fn status(&self) -> &'static str {
        if self.stale {
            return Display::Pending.status();
        }
        self.display.display.borrow().status()
    }

    fn pixel(&self, x: u32, y: u32) -> Result<[u8; 3]> {
        let display = self.display.display.borrow();
        let frame = display
            .pixels()
            .filter(|_| !self.stale)
            .ok_or("shader frame has not been committed")?;
        if x >= frame.width || y >= frame.height {
            return Err("shader pixel is outside the committed frame".into());
        }
        let index = (y as usize * frame.width as usize + x as usize) * 4;
        Ok([
            frame.bgra[index + 2],
            frame.bgra[index + 1],
            frame.bgra[index],
        ])
    }
}

impl NativeShaderView {
    fn needs_submit(&self) -> bool {
        let (Some(size), Some(inputs)) = (self.size, self.wanted.as_ref()) else {
            return false;
        };
        self.sent
            .as_ref()
            .is_none_or(|(sent_size, sent_inputs)| *sent_size != size || sent_inputs != inputs)
    }

    fn matches_committed(&self) -> bool {
        !self.awaiting_frame
            && matches!(
                (self.size, self.wanted.as_ref(), self.sent.as_ref()),
                (Some(size), Some(inputs), Some((sent_size, sent_inputs)))
                    if *sent_size == size && sent_inputs == inputs
            )
    }

    fn sync_pending(&mut self) {
        if self.matches_committed() {
            self.stale = false;
        }
        let needs = self.needs_submit();
        PENDING_SUBMIT.with_borrow_mut(|pending| {
            if needs {
                pending.insert(self.id);
            } else {
                pending.remove(&self.id);
            }
        });
    }

    fn retire(&self) {
        RENDERER.with_borrow(|worker| {
            if let Some(worker) = worker {
                worker.retire(self.id);
            }
        });
    }

    fn publish(&mut self, display: Display) {
        if let Display::Failed(error, Some(_)) = &display {
            eprintln!("roc-native-windows shader fallback: {error}");
        }
        let frame = display.pixels().cloned();
        let size = frame
            .as_ref()
            .map_or((0, 0), |frame| (frame.width as i32, frame.height as i32));
        let display = if let Err(error) = self.picture.update(frame, false, size) {
            Display::Failed(error, None)
        } else {
            display
        };
        self.stale = false;
        self.display.display.replace(display);
        // SAFETY: Only painting on the UI thread reads the published pixels.
        crate::native::invalidate(self.hwnd, false);
    }
}

impl Drop for NativeShaderView {
    fn drop(&mut self) {
        PENDING_SUBMIT.with_borrow_mut(|pending| {
            pending.remove(&self.id);
        });
        self.retire();
        // SAFETY: Detach before dropping the Box registered as native user data.
        unsafe { RemoveWindowSubclass(self.hwnd, Some(paint), SUBCLASS) };
    }
}

unsafe extern "system" fn paint(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    _: usize,
    data: usize,
) -> LRESULT {
    // SAFETY: The view owns the subclass state until explicit detach or
    // WM_NCDESTROY. The storage is read and written only on its UI thread.
    unsafe {
        match message {
            WM_ERASEBKGND => 1,
            WM_PAINT | WM_PRINTCLIENT => {
                let _paint = (message == WM_PAINT).then(|| crate::work::paint(hwnd as usize));
                let state = &*(data as *const Painted);
                let background = state.background.get();
                let Ok(display) = state.display.try_borrow() else {
                    return DefSubclassProc(hwnd, message, wparam, lparam);
                };
                if display.pixels().is_some() {
                    return DefSubclassProc(hwnd, message, wparam, lparam);
                }
                if message == WM_PAINT {
                    let mut painting = PAINTSTRUCT::default();
                    let dc = BeginPaint(hwnd, &mut painting);
                    draw_placeholder(hwnd, dc, &display, background);
                    EndPaint(hwnd, &painting);
                } else {
                    draw_placeholder(hwnd, wparam as HDC, &display, background);
                }
                0
            }
            WM_NCDESTROY => {
                RemoveWindowSubclass(hwnd, Some(paint), SUBCLASS);
                DefSubclassProc(hwnd, message, wparam, lparam)
            }
            _ => DefSubclassProc(hwnd, message, wparam, lparam),
        }
    }
}

/// A shader backdrop's bake requests and results. It shares the shader
/// views' worker and readiness, so a spec waits for the bake too.
struct NativeBackdrop {
    id: u64,
    wanted: Option<Inputs>,
    /// The window's client size in pixels.
    window: Option<(u32, u32)>,
    revision: u64,
    sent: Option<((u32, u32), Inputs)>,
    awaiting: bool,
}

impl NativeBackdrop {
    fn new() -> Result<Self> {
        let id = NEXT_SURFACE.with(|next| {
            let current = next.get();
            next.set(
                current
                    .checked_add(1)
                    .ok_or("shader surface identifiers exhausted")?,
            );
            Ok::<_, String>(current)
        })?;
        Ok(Self {
            id,
            wanted: None,
            window: None,
            revision: 0,
            sent: None,
            awaiting: false,
        })
    }

    fn needs_submit(&self) -> bool {
        match (self.window, &self.wanted) {
            (Some(window), Some(inputs)) => self
                .sent
                .as_ref()
                .is_none_or(|(sent_window, sent)| *sent_window != window || sent != inputs),
            _ => false,
        }
    }

    fn sync_pending(&mut self) {
        let needs = self.needs_submit();
        PENDING_SUBMIT.with_borrow_mut(|pending| {
            if needs {
                pending.insert(self.id);
            } else {
                pending.remove(&self.id);
            }
        });
    }

    fn retire(&mut self) {
        self.awaiting = false;
        RENDERER.with_borrow(|worker| {
            if let Some(worker) = worker {
                worker.retire(self.id);
            }
        });
    }
}

/// The largest bake the worker accepts for a window of this size: the
/// whole client area, or a scaled copy the ground stretches to fit.
fn bake_size(width: u32, height: u32) -> FrameSize {
    let (w, h) = (f64::from(width), f64::from(height));
    let reduce = (w / 4096.0)
        .max(h / 4096.0)
        .max((w * h / 8_388_608.0).sqrt())
        .max(1.0);
    FrameSize {
        width: ((w / reduce).floor() as u32).clamp(1, 4096),
        height: ((h / reduce).floor() as u32).clamp(1, 4096),
    }
}

impl BackdropBake for NativeBackdrop {
    fn set_inputs(&mut self, inputs: Inputs) {
        self.wanted = Some(inputs);
        self.sync_pending();
    }

    fn set_size(&mut self, width: i32, height: i32) {
        self.window = u32::try_from(width)
            .ok()
            .zip(u32::try_from(height).ok())
            .filter(|&(width, height)| width > 0 && height > 0);
        if self.window.is_none() && self.sent.take().is_some() {
            self.retire();
        }
        self.sync_pending();
    }

    fn poll(&mut self) -> Option<Option<Arc<Pixels>>> {
        PENDING_SUBMIT.with_borrow_mut(|pending| {
            pending.remove(&self.id);
        });
        let (Some(window), Some(inputs)) = (self.window, self.wanted.as_ref()) else {
            return None;
        };
        if self.needs_submit() {
            self.revision = self.revision.wrapping_add(1);
            let (width, height) = window;
            let mut baked = inputs.clone();
            baked.builtins.extend([
                ("width", width as f32),
                ("height", height as f32),
                ("aspect", width as f32 / height as f32),
            ]);
            let request = Snapshot {
                revision: self.revision,
                size: bake_size(width, height),
                inputs: baked,
            };
            let result = RENDERER.with_borrow_mut(|worker| {
                if worker.is_none() {
                    *worker = Some(Worker::start()?);
                }
                worker.as_ref().unwrap().submit(self.id, request);
                Ok::<_, String>(())
            });
            self.sent = Some((window, inputs.clone()));
            if let Err(error) = result {
                eprintln!("roc-native-windows shader backdrop: {error}");
                self.awaiting = false;
                return Some(None);
            }
            self.awaiting = true;
        }
        if !self.awaiting {
            return None;
        }
        let (revision, display) = RENDERER
            .with_borrow(|worker| worker.as_ref().and_then(|worker| worker.frame(self.id)))?;
        if revision != self.revision {
            return None;
        }
        self.awaiting = false;
        match display {
            Display::Rendered(pixels) => Some(Some(pixels)),
            Display::Failed(error, _) => {
                eprintln!("roc-native-windows shader backdrop: {error}");
                Some(None)
            }
            Display::Pending => None,
        }
    }
}

impl Drop for NativeBackdrop {
    fn drop(&mut self) {
        PENDING_SUBMIT.with_borrow_mut(|pending| {
            pending.remove(&self.id);
        });
        self.retire();
    }
}

/// Fill with the palette background, or the system window colour before
/// the first sync, and write the status in a readable colour.
fn draw_placeholder(hwnd: HWND, dc: HDC, display: &Display, background: Option<u32>) {
    if dc.is_null() {
        return;
    }
    let mut rect = RECT::default();
    let message = match display {
        Display::Failed(error, None) => format!("Shader preview unavailable\n{error}"),
        _ => "Preparing shader previewâ€¦".into(),
    };
    let text = wide(&message);
    // SAFETY: GDI owns the DC throughout this callback and reads live UTF-16.
    unsafe {
        GetClientRect(hwnd, &mut rect);
        let fill = background.unwrap_or_else(|| GetSysColor(COLOR_WINDOW));
        SetDCBrushColor(dc, fill);
        FillRect(dc, &rect, GetStockObject(DC_BRUSH));
        rect.left += 8;
        rect.top += 8;
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, placeholder_text(fill));
        crate::native::draw_text(dc, text.as_ptr(), -1, &mut rect, DT_WORDBREAK | DT_NOPREFIX);
    }
}

/// Black or white, whichever reads better on `background` (a COLORREF).
fn placeholder_text(background: u32) -> u32 {
    let [red, green, blue, _] = background.to_le_bytes();
    let luma = 299 * u32::from(red) + 587 * u32::from(green) + 114 * u32::from(blue);
    if luma >= 128_000 { 0 } else { 0x00ff_ffff }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn inputs(source: Source) -> Inputs {
        Inputs {
            assets: PathBuf::new(),
            shader: "tint".into(),
            parameters: String::new(),
            sampling: Sampling::Linear,
            sources: [source, Source::NoTexture],
            builtins: Vec::new(),
        }
    }

    fn pixels() -> Arc<Pixels> {
        Arc::new(Pixels {
            width: 1,
            height: 1,
            bgra: vec![0, 0, 255, 255],
        })
    }

    // paint-3: a texture change published Display::Pending, which dropped
    // the committed frame and painted the "Preparing shader preview"
    // placeholder until the worker answered. Before: pixels() was None
    // after the change. Now the frame stays and only the status is pending.
    #[test]
    fn texture_change_keeps_the_last_frame_on_screen() {
        crate::window::register_test_class();
        let window = crate::window::create_window("shader").unwrap();
        let mut view = NativeShaderView::attach(window.0).unwrap();
        view.set_inputs(inputs(Source::Raster(pixels())));
        view.publish(Display::Rendered(pixels()));
        assert_eq!(view.status(), "rendered");

        view.set_inputs(inputs(Source::Raster(pixels())));
        assert!(view.display.display.borrow().pixels().is_some());
        assert_eq!(view.status(), "pending");
        assert!(view.pixel(0, 0).is_err());

        view.publish(Display::Rendered(pixels()));
        assert_eq!(view.status(), "rendered");
        assert_eq!(view.pixel(0, 0).unwrap(), [255, 0, 0]);
        drop(view);
    }

    #[test]
    fn backdrop_bakes_fit_the_worker_and_keep_the_window_shape() {
        let exact = bake_size(1920, 1080);
        assert_eq!((exact.width, exact.height), (1920, 1080));
        for (width, height) in [(8000, 1000), (7680, 4320), (4096, 4096), (1, 9000)] {
            let size = bake_size(width, height);
            assert!(FrameSize::checked(size.width as i32, size.height as i32).is_ok());
            let wanted = f64::from(width) / f64::from(height);
            let baked = f64::from(size.width) / f64::from(size.height);
            assert!(
                (wanted / baked - 1.0).abs() < 0.01 || size.width == 1,
                "{size:?}"
            );
        }
    }

    // A backdrop bakes once per size, scheme or parameter change: the same
    // inputs again leave nothing pending, and a minimized window retires
    // its request.
    #[test]
    fn a_backdrop_is_pending_only_for_a_new_size_or_new_inputs() {
        roc_windows_register_direct3d();
        shutdown();
        let assets = Path::new("assets");
        let light = Inputs::backdrop(assets, "glow.cso", "hue=0.5", false, 1.0);
        let mut bake = NativeBackdrop::new().unwrap();
        bake.set_inputs(light.clone());
        assert!(ready(), "no size yet");
        bake.set_size(640, 480);
        assert!(!ready());
        bake.sent = Some(((640, 480), light.clone()));
        bake.set_inputs(light.clone());
        assert!(ready(), "the same inputs bake nothing");
        bake.set_inputs(Inputs::backdrop(assets, "glow.cso", "hue=0.5", true, 1.0));
        assert!(!ready(), "a scheme change bakes again");
        bake.set_inputs(light.clone());
        assert!(ready());
        bake.set_size(800, 480);
        assert!(!ready(), "a resize bakes again");
        bake.set_size(0, 0);
        assert!(ready() && bake.sent.is_none(), "a minimized window retires");
        drop(bake);
        shutdown();
    }

    #[test]
    fn placeholder_text_contrasts_with_its_background() {
        assert_eq!(placeholder_text(0x00ff_ffff), 0);
        assert_eq!(placeholder_text(0x0020_2020), 0x00ff_ffff);
    }

    #[test]
    fn ready_tracks_unsubmitted_changes_until_poll_or_drop() {
        crate::window::register_test_class();
        roc_windows_register_direct3d();
        configure(false);
        shutdown();
        assert!(ready());

        let window = crate::window::create_window("shader-ready").unwrap();
        let mut view = NativeShaderView::attach(window.0).unwrap();
        assert!(ready());

        view.set_inputs(inputs(Source::NoTexture));
        view.set_size(64, 64);
        assert!(!ready());

        // Hidden window poll clears pending submission without starting work.
        view.poll(window.0);
        assert!(ready());

        // Updating size again marks pending until dropped.
        view.set_size(128, 64);
        assert!(!ready());
        drop(view);
        assert!(ready());
        shutdown();
    }

    #[test]
    fn transient_texture_toggle_back_to_committed_clears_stale_status() {
        crate::window::register_test_class();
        roc_windows_register_direct3d();
        shutdown();

        let window = crate::window::create_window("shader-toggle").unwrap();
        let mut view = NativeShaderView::attach(window.0).unwrap();
        let a = inputs(Source::Asset("a.png".into()));
        let b = inputs(Source::Asset("b.png".into()));
        let size = FrameSize {
            width: 1,
            height: 1,
        };

        view.set_inputs(a.clone());
        view.set_size(1, 1);
        view.sent = Some((size, a.clone()));
        view.awaiting_frame = false;
        view.publish(Display::Rendered(pixels()));
        view.sync_pending();
        assert_eq!(view.status(), "rendered");
        assert!(ready());

        // Toggle A -> B -> A before poll(): returns cleanly to committed A.
        view.set_inputs(b.clone());
        assert_eq!(view.status(), "pending");
        assert!(!ready());

        view.set_inputs(a.clone());
        assert_eq!(view.status(), "rendered");
        assert_eq!(view.pixel(0, 0).unwrap(), [255, 0, 0]);
        assert!(ready());

        // If the committed state was an error (no pixels), toggling A -> B -> A
        // must clear `sent` so `poll()` re-submits instead of sticking in Pending.
        view.publish(Display::Failed("bad shader".into(), None));
        view.set_inputs(b);
        assert_eq!(view.status(), "pending");
        assert!(view.sent.is_none());
        view.set_inputs(a);
        assert!(view.needs_submit());
        assert!(!ready());
        drop(view);
        shutdown();
    }

    #[test]
    fn invalid_size_clears_sent_so_returning_to_prior_size_resubmits() {
        crate::window::register_test_class();
        roc_windows_register_direct3d();
        shutdown();

        let window = crate::window::create_window("shader-size").unwrap();
        let mut view = NativeShaderView::attach(window.0).unwrap();
        let a = inputs(Source::NoTexture);
        let size = FrameSize {
            width: 32,
            height: 32,
        };

        view.set_inputs(a.clone());
        view.set_size(32, 32);
        view.sent = Some((size, a));
        view.awaiting_frame = false;
        view.publish(Display::Rendered(pixels()));
        view.sync_pending();
        assert_eq!(view.status(), "rendered");

        // An invalid size publishes Failed and clears `sent`.
        view.set_size(5000, 32);
        assert_eq!(view.status(), "error");
        assert!(view.sent.is_none());

        // Returning to the previous valid size before poll() must schedule a resubmit.
        view.set_size(32, 32);
        assert!(view.needs_submit());
        assert!(!ready());

        // Collapsing to zero size retires any submitted request immediately.
        view.sent = Some((size, inputs(Source::NoTexture)));
        view.awaiting_frame = true;
        view.set_size(0, 0);
        assert!(view.sent.is_none());
        assert!(!view.awaiting_frame);
        assert!(ready());
        drop(view);
        shutdown();
    }
}
