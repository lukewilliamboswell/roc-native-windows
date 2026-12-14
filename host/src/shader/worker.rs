use super::d3d::{Driver, Gpu, Program, ViewGpu};
use super::motion::Timeline;
use super::native::{Display, Snapshot, Source};
use super::pacing::{RenderWake, Schedule};
use crate::Result;
use crate::raster::{Pixels, decode_asset};
use crate::shader::bytecode::{MAX_BYTES, Reflection, parameters};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

type Surfaces<T> = BTreeMap<u64, T>;
type Images = [Option<Result<Arc<Pixels>>>; 2];
type Frame = (u64, Display);

const FRAME_INTERVAL: Duration = Duration::from_millis(16);

#[derive(Default)]
struct Mailbox {
    live: Surfaces<u64>,
    wanted: Surfaces<Snapshot>,
    decode: Surfaces<Decode>,
    decoded: Surfaces<Decoded>,
    frames: Surfaces<Frame>,
    ready: Surfaces<u64>,
    retired: BTreeSet<u64>,
    stop: bool,
    visibility_changed: bool,
}

struct Shared {
    state: Mutex<Mailbox>,
    render: RenderWake,
    decode: Condvar,
}

impl Shared {
    fn new() -> Result<Self> {
        Ok(Self {
            state: Mutex::default(),
            render: RenderWake::new()?,
            decode: Condvar::new(),
        })
    }
}

pub(super) struct Worker {
    shared: Arc<Shared>,
    render: Option<JoinHandle<()>>,
    decode: Option<JoinHandle<()>>,
}

impl Worker {
    pub(super) fn start() -> Result<Self> {
        let shared = Arc::new(Shared::new()?);
        let mut worker = Self {
            shared: shared.clone(),
            render: None,
            decode: None,
        };
        let lane = shared.clone();
        worker.decode = Some(
            thread::Builder::new()
                .name("roc-windows-shader-assets".into())
                .spawn(move || decode_loop(&lane))
                .map_err(|err| format!("start shader asset worker: {err}"))?,
        );
        worker.render = Some(
            thread::Builder::new()
                .name("roc-windows-d3d11".into())
                .spawn(move || render_loop(&shared))
                .map_err(|err| format!("start Direct3D worker: {err}"))?,
        );
        Ok(worker)
    }

    pub(super) fn submit(&self, id: u64, snapshot: Snapshot) {
        let mut state = self.shared.state.lock().unwrap();
        state.live.insert(id, snapshot.revision);
        state.wanted.insert(id, snapshot);
        state.frames.remove(&id);
        self.shared.render.notify_one();
    }

    pub(super) fn wake(&self) {
        self.shared.state.lock().unwrap().visibility_changed = true;
        self.shared.render.notify_one();
    }

    pub(super) fn retire(&self, id: u64) {
        let mut state = self.shared.state.lock().unwrap();
        if state.live.remove(&id).is_some() {
            state.wanted.remove(&id);
            state.decode.remove(&id);
            state.decoded.remove(&id);
            state.ready.remove(&id);
            state.frames.remove(&id);
            state.retired.insert(id);
            self.shared.render.notify_one();
        }
    }

    pub(super) fn frame(&self, id: u64) -> Option<Frame> {
        self.shared.state.lock().unwrap().frames.remove(&id)
    }

    pub(super) fn idle(&self) -> bool {
        let state = self.shared.state.lock().unwrap();
        state.frames.is_empty()
            && state
                .live
                .iter()
                .all(|(id, revision)| state.ready.get(id) == Some(revision))
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        self.shared.state.lock().unwrap().stop = true;
        self.shared.render.notify_one();
        self.shared.decode.notify_one();
        // Neither worker owns HWNDs or needs UI message dispatch.
        for lane in [self.render.take(), self.decode.take()]
            .into_iter()
            .flatten()
        {
            let _ = lane.join();
        }
    }
}

struct Decode {
    assets: PathBuf,
    sources: [Source; 2],
    reuse: Images,
}

struct Decoded {
    sources: [Source; 2],
    images: Images,
}

const MAX_CACHED_ASSETS: usize = 64;
const MAX_CACHED_PROGRAMS: usize = 64;

fn decode_loop(shared: &Shared) {
    let mut cache: HashMap<(PathBuf, String), Arc<Pixels>> = HashMap::new();
    // Whether this thread has decoded since it last flushed its
    // observatory records.
    let mut decoded = false;
    loop {
        let (id, job) = {
            let mut state = shared.state.lock().unwrap();
            loop {
                if state.stop {
                    return;
                }
                if let Some(item) = state.decode.pop_first() {
                    break item;
                }
                if decoded {
                    // The queue is drained: hand the records over first.
                    decoded = false;
                    drop(state);
                    crate::observe::flush_thread();
                    state = shared.state.lock().unwrap();
                    continue;
                }
                state = shared.decode.wait(state).unwrap();
            }
        };
        decoded = true;
        let span = crate::work::span_with(crate::work::Span::ShaderRender, id);
        let mut images = job.reuse;
        for (index, target) in images.iter_mut().enumerate() {
            if target.is_none() {
                *target = match &job.sources[index] {
                    Source::NoTexture | Source::Waiting => None,
                    Source::Asset(name) => {
                        let key = (job.assets.clone(), name.clone());
                        if let Some(cached) = cache.get(&key) {
                            Some(Ok(cached.clone()))
                        } else {
                            let decoded = decode_asset(&job.assets, name);
                            if let Ok(pixels) = &decoded {
                                if cache.len() >= MAX_CACHED_ASSETS {
                                    cache.clear();
                                }
                                cache.insert(key, pixels.clone());
                            }
                            Some(decoded)
                        }
                    }
                    Source::Raster(data) => Some(Ok(data.clone())),
                };
            }
        }
        drop(span);
        let mut state = shared.state.lock().unwrap();
        if !state.stop && state.live.contains_key(&id) {
            state.decoded.insert(
                id,
                Decoded {
                    sources: job.sources,
                    images,
                },
            );
            shared.render.notify_one();
        }
    }
}

struct View {
    wanted: Snapshot,
    preparing: Option<[Source; 2]>,
    images: Option<Decoded>,
    program: Result<Arc<Program>>,
    gpu: ViewGpu,
    timeline: Timeline,
    schedule: Schedule,
    failed: bool,
}

impl View {
    fn new(wanted: Snapshot, programs: &mut HashMap<(PathBuf, String), Arc<Program>>) -> Self {
        let program = cached_program(&wanted, programs);
        Self {
            wanted,
            preparing: None,
            images: None,
            program,
            gpu: ViewGpu::default(),
            timeline: Timeline::default(),
            schedule: Schedule::default(),
            failed: false,
        }
    }

    fn update(
        &mut self,
        wanted: Snapshot,
        programs: &mut HashMap<(PathBuf, String), Arc<Program>>,
    ) {
        if self.wanted.shader != wanted.shader || self.wanted.assets != wanted.assets {
            self.program = cached_program(&wanted, programs);
        }
        if self.wanted.motion.is_some() != wanted.motion.is_some() {
            self.timeline = Timeline::default();
        }
        if self.wanted.clock != wanted.clock {
            self.schedule = Schedule::default();
            self.timeline.reset_sample();
            if let Some(motion) = &wanted.motion {
                *motion.live.stats.lock().unwrap() = None;
            }
        }
        self.failed = false;
        self.wanted = wanted;
    }

    fn needs_images(&self) -> bool {
        self.images
            .as_ref()
            .is_none_or(|images| images.sources != self.wanted.sources)
    }

    fn prepare(&mut self, id: u64, shared: &Shared) {
        if self.preparing.as_ref() == Some(&self.wanted.sources) {
            return;
        }
        self.preparing = Some(self.wanted.sources.clone());
        let reuse = std::array::from_fn(|at| {
            let last = self.images.as_ref()?;
            (last.sources[at] == self.wanted.sources[at])
                .then(|| last.images[at].clone())
                .flatten()
        });
        let mut state = shared.state.lock().unwrap();
        if state.live.contains_key(&id) {
            state.decode.insert(
                id,
                Decode {
                    assets: self.wanted.assets.clone(),
                    sources: self.wanted.sources.clone(),
                    reuse,
                },
            );
            shared.decode.notify_one();
        }
    }

    fn deadline(&mut self) -> Option<Instant> {
        let motion = self.wanted.motion.as_ref()?;
        if motion.stepped.is_some()
            || self.failed
            || self.needs_images()
            || self.wanted.sources.contains(&Source::Waiting)
            || !motion.clock.running
            || !motion.live.visible()
        {
            self.schedule = Schedule::default();
            self.timeline.reset_sample();
            return None;
        }
        self.schedule.next
    }

    fn display(&mut self, gpu: &Result<Gpu>) -> Display {
        let images = self.images.as_ref().unwrap();
        let result = (|| {
            let program = self.program.as_ref().map_err(Clone::clone)?;
            let gpu = gpu.as_ref().map_err(Clone::clone)?;
            let mut parameters = parameters(&self.wanted.parameters)?;
            for &(name, value) in &self.wanted.builtins {
                if program.reflection.declares(name) {
                    parameters.entry(name.into()).or_insert(value);
                }
            }
            if let Some(motion) = &self.wanted.motion {
                if motion.stepped.is_none() && motion.clock.running && motion.live.visible() {
                    let now = Instant::now();
                    if let Some(delta) = self.schedule.start(now, motion.clock.pacing) {
                        self.timeline.advance(delta);
                    }
                } else {
                    self.schedule = Schedule::default();
                    self.timeline.reset_sample();
                }
                for (name, value) in motion.stepped.unwrap_or(self.timeline).uniforms(motion) {
                    if program.reflection.declares(name) {
                        parameters.entry(name.into()).or_insert(value);
                    }
                }
            }
            let mut textures = [None, None];
            for (index, needed) in program.reflection.textures.iter().copied().enumerate() {
                if needed {
                    textures[index] = images.images[index].clone().transpose()?;
                }
            }
            gpu.draw(&mut self.gpu, program, &textures, &parameters, &self.wanted)
        })();
        if matches!(result, Ok(Display::Presented))
            && self.schedule.next.is_some()
            && let Some(motion) = &self.wanted.motion
            && let Some(delta) = self.schedule.finish(Instant::now())
        {
            self.timeline.sample(delta, motion);
        }
        self.failed = result.is_err();
        result.unwrap_or_else(Display::Failed)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum BackendTier {
    Hardware,
    HardwareRetried,
    Warp,
    Unavailable,
}

struct DeviceLadder<G = Gpu> {
    tier: Option<BackendTier>,
    device: Option<Result<G>>,
}

impl<G> Default for DeviceLadder<G> {
    fn default() -> Self {
        Self {
            tier: None,
            device: None,
        }
    }
}

impl<G> DeviceLadder<G> {
    fn ensure(&mut self, create: &mut impl FnMut(Driver) -> Result<G>) -> &Result<G> {
        if self.device.is_none() {
            match create(Driver::Hardware) {
                Ok(gpu) => {
                    self.tier = Some(BackendTier::Hardware);
                    self.device = Some(Ok(gpu));
                }
                Err(hw_err) => match create(Driver::Warp) {
                    Ok(gpu) => {
                        self.tier = Some(BackendTier::Warp);
                        self.device = Some(Ok(gpu));
                    }
                    Err(warp_err) => {
                        self.tier = Some(BackendTier::Unavailable);
                        self.device = Some(Err(format!(
                            "Direct3D 11 is unavailable ({hw_err}, {warp_err})"
                        )));
                    }
                },
            }
        }
        self.device.as_ref().unwrap()
    }

    fn recover(&mut self, create: &mut impl FnMut(Driver) -> Result<G>) {
        // Release the removed device before allocating its replacement.
        self.device = None;
        match self.tier {
            Some(BackendTier::Hardware) => match create(Driver::Hardware) {
                Ok(gpu) => {
                    self.tier = Some(BackendTier::HardwareRetried);
                    self.device = Some(Ok(gpu));
                }
                Err(hw_err) => match create(Driver::Warp) {
                    Ok(gpu) => {
                        self.tier = Some(BackendTier::Warp);
                        self.device = Some(Ok(gpu));
                    }
                    Err(warp_err) => {
                        self.tier = Some(BackendTier::Unavailable);
                        self.device = Some(Err(format!(
                            "Direct3D 11 is unavailable ({hw_err}, {warp_err})"
                        )));
                    }
                },
            },
            Some(BackendTier::HardwareRetried) => match create(Driver::Warp) {
                Ok(gpu) => {
                    self.tier = Some(BackendTier::Warp);
                    self.device = Some(Ok(gpu));
                }
                Err(warp_err) => {
                    self.tier = Some(BackendTier::Unavailable);
                    self.device = Some(Err(format!(
                        "Direct3D 11 WARP fallback failed ({warp_err})"
                    )));
                }
            },
            Some(BackendTier::Warp | BackendTier::Unavailable) | None => {
                self.tier = Some(BackendTier::Unavailable);
                self.device = Some(Err(
                    "Direct3D 11 device is unavailable after WARP device loss".into(),
                ));
            }
        }
    }
}

fn take_batch(
    shared: &Shared,
    deadline: Option<Instant>,
) -> Option<(Surfaces<Snapshot>, Surfaces<Decoded>, BTreeSet<u64>)> {
    let mut state = shared.state.lock().unwrap();
    while !state.stop
        && state.wanted.is_empty()
        && state.decoded.is_empty()
        && state.retired.is_empty()
        && !state.visibility_changed
    {
        if deadline.is_some_and(|at| at <= Instant::now()) {
            break;
        }
        drop(state);
        shared.render.wait(deadline);
        state = shared.state.lock().unwrap();
    }
    state.visibility_changed = false;
    if state.stop {
        return None;
    }
    Some((
        std::mem::take(&mut state.wanted),
        std::mem::take(&mut state.decoded),
        std::mem::take(&mut state.retired),
    ))
}

fn apply_batch(
    views: &mut Surfaces<View>,
    programs: &mut HashMap<(PathBuf, String), Arc<Program>>,
    live: &BTreeSet<u64>,
    wanted: Surfaces<Snapshot>,
    decoded: Surfaces<Decoded>,
    retired: BTreeSet<u64>,
) -> BTreeSet<u64> {
    for id in retired {
        views.remove(&id);
    }
    views.retain(|id, _| live.contains(id));
    let mut dirty = BTreeSet::new();
    for (id, snapshot) in wanted {
        if !live.contains(&id) {
            continue;
        }
        dirty.insert(id);
        if let Some(view) = views.get_mut(&id) {
            view.update(snapshot, programs);
        } else {
            views.insert(id, View::new(snapshot, programs));
        }
    }
    for (id, data) in decoded {
        if let Some(view) = views.get_mut(&id)
            && view.wanted.sources == data.sources
        {
            let already_loaded = view
                .images
                .as_ref()
                .is_some_and(|current| current.sources == data.sources);
            view.images = Some(data);
            view.preparing = None;
            if !already_loaded {
                dirty.insert(id);
            }
        }
    }
    dirty
}

fn cached_program(
    snapshot: &Snapshot,
    cache: &mut HashMap<(PathBuf, String), Arc<Program>>,
) -> Result<Arc<Program>> {
    let key = (snapshot.assets.clone(), snapshot.shader.clone());
    if let Some(program) = cache.get(&key) {
        return Ok(program.clone());
    }
    let program = Arc::new(load_program(snapshot)?);
    if cache.len() >= MAX_CACHED_PROGRAMS {
        cache.clear();
    }
    cache.insert(key, program.clone());
    Ok(program)
}

fn render_loop(shared: &Shared) {
    let mut views = Surfaces::<View>::new();
    let mut programs: HashMap<(PathBuf, String), Arc<Program>> = HashMap::new();
    let mut gpu = DeviceLadder::<Gpu>::default();
    let mut deadline = Instant::now();
    let mut flush_at = deadline;
    loop {
        let next = views.values_mut().filter_map(View::deadline).min();
        // Uncapped views can produce tens of thousands of spans per second.
        // Flush partial recording chunks before sleeping, or once per
        // normal frame while busy. Full chunks already submit themselves.
        if crate::observe::on() {
            let now = Instant::now();
            if now >= flush_at || next.is_none_or(|at| at > now) {
                crate::observe::flush_thread();
                flush_at = now + FRAME_INTERVAL;
            }
        }
        let Some((mut wanted, mut decoded, mut retired)) = take_batch(shared, next) else {
            return;
        };
        // Coalesce new input received during the normal 60 Hz frame interval.
        if next.is_none() {
            while deadline > Instant::now() && !shared.state.lock().unwrap().stop {
                shared.render.wait(Some(deadline));
            }
        }
        let live = {
            let mut state = shared.state.lock().unwrap();
            if state.stop {
                return;
            }
            wanted.append(&mut state.wanted);
            decoded.append(&mut state.decoded);
            retired.append(&mut state.retired);
            state.live.keys().copied().collect::<BTreeSet<_>>()
        };
        let batch = crate::work::span(crate::work::Span::ShaderRender);
        let mut dirty = apply_batch(&mut views, &mut programs, &live, wanted, decoded, retired);
        for (&id, view) in &mut views {
            if view
                .wanted
                .motion
                .as_ref()
                .is_some_and(|m| m.stepped.is_none() && m.clock.running && m.live.visible())
                && !view.failed
                && !view.needs_images()
                && view.deadline().is_none_or(|at| at <= Instant::now())
            {
                dirty.insert(id);
            }
        }
        let mut retry = Vec::new();
        let mut lost = false;
        for id in dirty {
            let view = views.get_mut(&id).unwrap();
            if view.wanted.sources.contains(&Source::Waiting) {
                continue;
            }
            if view.needs_images() {
                view.prepare(id, shared);
                continue;
            }
            if view
                .deadline()
                .is_some_and(|deadline| deadline > Instant::now())
            {
                continue;
            }
            if lost {
                retry.push(id);
                continue;
            }
            let device = gpu.ensure(&mut Gpu::create);
            let frame = view.display(device);
            if matches!(frame, Display::Failed(..)) && device.as_ref().is_ok_and(Gpu::removed) {
                lost = true;
                retry.push(id);
                continue;
            }
            publish(shared, id, view.wanted.revision, frame);
        }
        while !retry.is_empty() {
            // GPU objects are device-specific. Decoded inputs and bytecode can
            // be reused without scheduling another asset read.
            for view in views.values_mut() {
                view.gpu = ViewGpu::default();
            }
            gpu.recover(&mut Gpu::create);
            let mut next_retry = Vec::new();
            let mut lost_again = false;
            for id in retry {
                let view = views.get_mut(&id).unwrap();
                if lost_again {
                    next_retry.push(id);
                    continue;
                }
                let device = gpu.ensure(&mut Gpu::create);
                let frame = view.display(device);
                if matches!(frame, Display::Failed(..)) && device.as_ref().is_ok_and(Gpu::removed) {
                    lost_again = true;
                    next_retry.push(id);
                    continue;
                }
                publish(shared, id, view.wanted.revision, frame);
            }
            retry = next_retry;
        }
        drop(batch);
        deadline = Instant::now() + FRAME_INTERVAL;
    }
}

fn publish(shared: &Shared, id: u64, revision: u64, frame: Display) {
    let mut state = shared.state.lock().unwrap();
    if state.live.get(&id) == Some(&revision) && state.ready.get(&id) != Some(&revision) {
        state.frames.insert(id, (revision, frame));
        state.ready.insert(id, revision);
    }
}

fn load_program(snapshot: &Snapshot) -> Result<Program> {
    let name = crate::asset_catalog::resolve(&snapshot.shader)?;
    if !Path::new(name)
        .extension()
        .is_some_and(|extension| extension.eq_ignore_ascii_case("cso"))
    {
        return Err(format!(
            "expected a .cso shader asset: {:?}",
            snapshot.shader
        ));
    }
    let mut bytes = Vec::new();
    crate::rooted::read_asset(&snapshot.assets, name)?
        .take(MAX_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|err| format!("could not read shader {:?}: {err}", snapshot.shader))?;
    let reflection =
        Reflection::read(&bytes).map_err(|err| format!("shader {:?}: {err}", snapshot.shader))?;
    Ok(Program { bytes, reflection })
}

#[cfg(test)]
mod tests {
    use super::super::native::{FrameSize, Inputs, Sampling};
    use super::*;

    fn snapshot(revision: u64, source: Source) -> Snapshot {
        Snapshot {
            motion: None,
            revision,
            size: FrameSize {
                width: 4,
                height: 4,
            },
            inputs: Inputs {
                clock: None,
                assets: PathBuf::new(),
                shader: "missing.cso".into(),
                parameters: String::new(),
                sampling: Sampling::Linear,
                sources: [source, Source::NoTexture],
                builtins: Vec::new(),
            },
        }
    }

    fn pixels() -> Arc<Pixels> {
        Arc::new(Pixels {
            width: 1,
            height: 1,
            bgra: vec![0, 0, 255, 255],
        })
    }

    #[test]
    fn device_ladder_steps_monotonically_without_oscillating() {
        let mut attempts = Vec::new();
        let mut ladder = DeviceLadder::<Driver>::default();
        let mut always_ok = |driver: Driver| {
            attempts.push(driver);
            Ok(driver)
        };

        assert_eq!(*ladder.ensure(&mut always_ok), Ok(Driver::Hardware));
        assert_eq!(ladder.tier, Some(BackendTier::Hardware));

        ladder.recover(&mut always_ok);
        assert_eq!(ladder.tier, Some(BackendTier::HardwareRetried));
        assert_eq!(ladder.device, Some(Ok(Driver::Hardware)));

        ladder.recover(&mut always_ok);
        assert_eq!(ladder.tier, Some(BackendTier::Warp));
        assert_eq!(ladder.device, Some(Ok(Driver::Warp)));

        ladder.recover(&mut always_ok);
        assert_eq!(ladder.tier, Some(BackendTier::Unavailable));
        assert!(ladder.device.as_ref().unwrap().is_err());

        // Further recovery stays Unavailable and never re-attempts hardware or WARP.
        ladder.recover(&mut always_ok);
        assert_eq!(ladder.tier, Some(BackendTier::Unavailable));
        assert_eq!(
            attempts,
            vec![Driver::Hardware, Driver::Hardware, Driver::Warp]
        );

        // Hardware creation failure on initial ensure steps directly to WARP.
        let mut hw_fails = DeviceLadder::<Driver>::default();
        let mut only_warp = |driver: Driver| match driver {
            Driver::Hardware => Err("hardware: from_device failed".into()),
            Driver::Warp => Ok(Driver::Warp),
        };
        assert_eq!(*hw_fails.ensure(&mut only_warp), Ok(Driver::Warp));
        assert_eq!(hw_fails.tier, Some(BackendTier::Warp));

        // Both failing steps directly to Unavailable.
        let mut both_fail = DeviceLadder::<Driver>::default();
        let mut none_ok = |driver: Driver| Err(format!("{driver:?} unavailable"));
        assert!(both_fail.ensure(&mut none_ok).is_err());
        assert_eq!(both_fail.tier, Some(BackendTier::Unavailable));
    }

    #[test]
    fn publish_is_idempotent_per_revision_and_drops_obsolete() {
        let shared = Arc::new(Shared::new().unwrap());
        {
            let mut state = shared.state.lock().unwrap();
            state.live.insert(1, 1);
            state.wanted.insert(1, snapshot(1, Source::NoTexture));
        }

        publish(&shared, 1, 1, Display::Rendered(pixels()));
        {
            let mut state = shared.state.lock().unwrap();
            assert!(state.frames.remove(&1).is_some());
            assert!(
                state.frames.is_empty()
                    && state
                        .live
                        .iter()
                        .all(|(id, rev)| state.ready.get(id) == Some(rev))
            );
        }

        // Duplicate publish for an already-ready revision must not re-populate `frames`.
        publish(&shared, 1, 1, Display::Rendered(pixels()));
        {
            let state = shared.state.lock().unwrap();
            assert!(state.frames.is_empty());
        }

        // Submitting revision 2 rejects an obsolete revision 1 publish.
        {
            let mut state = shared.state.lock().unwrap();
            state.live.insert(1, 2);
            state.wanted.insert(1, snapshot(2, Source::NoTexture));
            state.frames.remove(&1);
        }
        publish(&shared, 1, 1, Display::Rendered(pixels()));
        {
            let state = shared.state.lock().unwrap();
            assert!(state.frames.is_empty());
            assert_eq!(state.ready.get(&1), Some(&1));
        }
    }

    #[test]
    fn retire_then_resubmit_clears_stale_preparing_and_avoids_decode_deadlock() {
        let shared = Arc::new(Shared::new().unwrap());
        let mut views = Surfaces::<View>::new();
        let mut programs = HashMap::new();
        let src = Source::Asset("scan.png".into());

        // Surface 1 began preparing `src` for revision 1.
        let mut view = View::new(snapshot(1, src.clone()), &mut programs);
        view.preparing = Some([src.clone(), Source::NoTexture]);
        views.insert(1, view);

        // UI retired surface 1 (clearing Mailbox.decode) and re-submitted revision 2
        // before render_loop processed the retirement.
        let mut live = BTreeSet::new();
        live.insert(1);
        let mut wanted = Surfaces::new();
        wanted.insert(1, snapshot(2, src.clone()));
        let mut retired = BTreeSet::new();
        retired.insert(1);

        let dirty = apply_batch(
            &mut views,
            &mut programs,
            &live,
            wanted,
            Surfaces::new(),
            retired,
        );
        assert!(dirty.contains(&1));
        assert!(views[&1].preparing.is_none());

        // `prepare()` must now enqueue a fresh decode job instead of returning early.
        shared.state.lock().unwrap().live.insert(1, 2);
        views.get_mut(&1).unwrap().prepare(1, &shared);
        assert!(shared.state.lock().unwrap().decode.contains_key(&1));
    }

    #[test]
    fn duplicate_decoded_arrival_does_not_re_dirty_loaded_view() {
        let mut views = Surfaces::<View>::new();
        let mut programs = HashMap::new();
        let src = Source::Asset("scan.png".into());
        let sources = [src.clone(), Source::NoTexture];

        let mut view = View::new(snapshot(1, src), &mut programs);
        view.images = Some(Decoded {
            sources: sources.clone(),
            images: [Some(Ok(pixels())), None],
        });
        views.insert(1, view);

        let mut live = BTreeSet::new();
        live.insert(1);
        let mut decoded = Surfaces::new();
        decoded.insert(
            1,
            Decoded {
                sources,
                images: [Some(Ok(pixels())), None],
            },
        );

        let dirty = apply_batch(
            &mut views,
            &mut programs,
            &live,
            Surfaces::new(),
            decoded,
            BTreeSet::new(),
        );
        assert!(dirty.is_empty());
    }
}
