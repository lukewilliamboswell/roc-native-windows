use super::motion::{Clock, Live, Motion, Timeline};
use super::worker::Worker;

use crate::Result;
use crate::raster::Pixels;
use crate::wire::{Key, Kind, Tree};
use std::cell::{Cell, RefCell};
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::sync::Arc;

thread_local! {
    static BACKEND: Cell<Option<Backend>> = const { Cell::new(None) };
    static RENDERER: RefCell<Option<Worker>> = const { RefCell::new(None) };
    static PENDING_SUBMIT: RefCell<BTreeSet<u64>> = const { RefCell::new(BTreeSet::new()) };
    static NEXT_SURFACE: Cell<u64> = const { Cell::new(1) };
}

#[derive(Clone, Copy)]
struct Backend {
    backdrop: fn() -> Result<Box<dyn BackdropBake>>,
    ready: fn() -> bool,
    shutdown: fn(),
}

/// A window or scene shader surface, baked on the Direct3D worker once per
/// size, scheme or parameter change rather than every frame.
pub(crate) trait BackdropBake {
    fn set_inputs(&mut self, inputs: Inputs);
    fn live(&self) -> Option<&Arc<Live>>;
    fn step(&mut self, ms: u32);
    /// The surface's pixel size; zero while minimized or collapsed.
    fn set_size(&mut self, width: i32, height: i32);
    /// Submit a pending bake and collect a finished one: `Some(Some(..))`
    /// for new pixels, `Some(None)` when baking failed and the solid
    /// ground should show.
    fn poll(&mut self) -> Option<Option<Arc<Pixels>>>;
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_direct3d() -> u8 {
    crate::grants::register(host_policy::grants::Feature::Direct3d, install)
}

fn install() {
    crate::raster::register_codecs();
    BACKEND.set(Some(Backend {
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
}

/// Register the Direct3D backend on this test thread, as
/// `Grants.direct3d` does for an app.
#[cfg(test)]
pub(crate) fn register_for_tests() {
    install();
}

/// Start a shader bake for a window backdrop or scene shader surface.
pub(crate) fn backdrop() -> Result<Box<dyn BackdropBake>> {
    let backend = BACKEND
        .get()
        .ok_or("a shader backdrop requires Grants.direct3d")?;
    (backend.backdrop)()
}

pub(super) fn visibility_changed() {
    RENDERER.with_borrow(|worker| {
        if let Some(worker) = worker {
            worker.wake();
        }
    });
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
    pub(crate) clock: Option<Clock>,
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
        dark: bool,
        scale: f32,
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
            clock: node.attr("shader-clock").map(|state| Clock {
                running: state == "running",
                cap: node
                    .attr("shader-fps")
                    .and_then(|s| s.parse::<u32>().ok())
                    .map(|n| n.clamp(1, 240)),
                pointer: node.attr("shader-pointer") == Some("enabled"),
                stats: node.attr("shader-stats") == Some("enabled"),
            }),
            builtins: vec![("dark", f32::from(u8::from(dark))), ("scale", scale)],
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
            clock: None,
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
    pub(super) motion: Option<Motion>,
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
    Presented,
    Failed(String),
}

/// A shader backdrop's bake requests and results on the shared shader worker.
struct NativeBackdrop {
    id: u64,
    wanted: Option<Inputs>,
    /// The target's pixel size.
    window: Option<(u32, u32)>,
    revision: u64,
    sent: Option<((u32, u32), Inputs)>,
    awaiting: bool,
    motion: Option<Motion>,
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
            motion: None,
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

/// The largest bake the worker accepts for a surface of this size: the
/// whole area, or a scaled copy the ground stretches to fit.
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
        self.motion = inputs.clock.map(|clock| {
            let mut motion = self.motion.take().unwrap_or_else(|| Motion {
                clock,
                live: Arc::default(),
                stepped: crate::spec::io::with(|_| Timeline::default()),
            });
            motion.clock = clock;
            motion.live.playing.store(
                clock.running && motion.stepped.is_none(),
                std::sync::atomic::Ordering::Release,
            );
            motion
        });
        self.wanted = Some(inputs);
        self.sync_pending();
    }

    fn live(&self) -> Option<&Arc<Live>> {
        self.motion.as_ref().map(|m| &m.live)
    }

    fn step(&mut self, ms: u32) {
        if let Some(motion) = &mut self.motion
            && motion.clock.running
            && let Some(mut time) = motion.stepped
        {
            time.advance(std::time::Duration::from_millis(ms.into()), motion);
            motion.stepped = Some(time);
            self.sent = None;
            self.sync_pending();
        }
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
                motion: self.motion.clone(),
                revision: self.revision,
                size: if self.motion.as_ref().is_some_and(|m| m.stepped.is_none()) {
                    FrameSize { width, height }
                } else {
                    bake_size(width, height)
                },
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
            Display::Failed(error) => {
                eprintln!("roc-native-windows shader backdrop: {error}");
                Some(None)
            }
            Display::Pending | Display::Presented => None,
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn backdrop_bakes_fit_the_worker_and_keep_the_window_shape() {
        let exact = bake_size(1920, 1080);
        assert_eq!((exact.width, exact.height), (1920, 1080));
        for (width, height) in [(8000, 1000), (7680, 4320), (4096, 4096), (1, 9000)] {
            let size = bake_size(width, height);
            assert!(size.width >= 1 && size.width <= 4096);
            assert!(size.height >= 1 && size.height <= 4096);
            assert!(u64::from(size.width) * u64::from(size.height) <= 8_388_608);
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
        install();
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
}
