//! Bind binary image inputs to the lifetime of mounted native nodes.
//!
//! # The image queue
//!
//! Raw pixels, packaged assets and resamples are prepared on one worker
//! thread. The queue never refuses work, so no number of images can fail
//! an app:
//!
//! * Each image has at most one queued source job and one queued resize
//!   job. A newer source for the same image replaces the queued one, and a
//!   finished result that was not yet shown is dropped. Each replacement
//!   counts `raster-dropped`. The queue is therefore bounded by the
//!   mounted images, and holds only the latest input of each.
//! * The worker takes jobs oldest first, so a busy image cannot starve
//!   the others.
//! * The jobs one sync queues form a batch. `poll` publishes a batch once
//!   the worker has finished all of it, so each image is published once
//!   and the whole batch lands in one native sync however the worker's
//!   timing falls. A batch still running after `PUBLISH_AFTER` publishes
//!   what is ready, so a very large batch still shows progress.
//! * A job queued while `PRESSURE_JOBS` jobs or `PRESSURE_BYTES` bytes
//!   are pending (waiting, being prepared or not yet published) counts
//!   `raster-backlog`. Each job counts `raster-queued`. The window thread
//!   counts all three, and only a
//!   poll retires pending work, so the counts do not depend on how far
//!   the worker got.

use crate::controls::picture::Resize;
use crate::raster::{self, AssetDecoder, MAX_PIXELS, Pixels, byte_count};
use crate::wire::{ASSET_IMAGE_TAG, Key, Kind, RASTER_BIND_EVENT, Reader, Tree};
use crate::work::Op;
use crate::{Event, Result};
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::path::PathBuf;
use std::sync::{Arc, Condvar, Mutex, Weak};
use std::time::{Duration, Instant};

const BIND: &str = RASTER_BIND_EVENT;
/// From this many pending jobs or bytes, each further job counts
/// `raster-backlog`. Nothing is refused.
const PRESSURE_JOBS: usize = 64;
const PRESSURE_BYTES: usize = 64 * 1024 * 1024;
/// How long a finished image waits for the rest of its batch. Tests wait
/// longer, so a loaded machine cannot split a batch they count.
#[cfg(not(test))]
const PUBLISH_AFTER: Duration = Duration::from_millis(100);
#[cfg(test)]
const PUBLISH_AFTER: Duration = Duration::from_secs(30);

type Picture = Option<Arc<Pixels>>;
pub(crate) type Update = (Key, Picture);

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Job {
    Source(Key),
    Resize(Key),
}

impl Job {
    fn key(self) -> Key {
        match self {
            Self::Source(key) | Self::Resize(key) => key,
        }
    }
}

pub(crate) struct ResizeUpdate {
    pub(crate) key: Key,
    pub(crate) source: Arc<Pixels>,
    pub(crate) image: Arc<Pixels>,
}

enum Prepared {
    Source(Arc<Pixels>),
    Resize(Arc<Pixels>, Arc<Pixels>),
}

pub(crate) struct Attachment {
    key: Key,
    source: Source,
}

enum Source {
    Ready(Picture),
    Raw {
        width: u32,
        height: u32,
        rgba: Vec<u8>,
    },
    Asset {
        root: PathBuf,
        name: String,
    },
    Resize(Resize),
}

impl Source {
    fn queued_bytes(&self) -> usize {
        match self {
            Self::Raw { rgba, .. } => rgba.len(),
            Self::Resize(Resize {
                size: (width, height),
                ..
            }) => byte_count(*width, *height).unwrap_or(0),
            _ => 0,
        }
    }
}

impl Attachment {
    pub(crate) fn read(handles: &[u64], reader: &mut Reader<'_>) -> Result<Self> {
        let key = usize::try_from(reader.u64()?).map_err(|_| "raster binding id overflow")?;
        let source = match reader.u8()? {
            0 => {
                if !handles.is_empty() {
                    return Err("empty raster attachment takes no handles".into());
                }
                Source::Ready(None)
            }
            1 => {
                if !handles.is_empty() {
                    return Err("raw raster attachment takes no handles".into());
                }
                let width = reader.u32()?;
                let height = reader.u32()?;
                let size = reader.u32()? as usize;
                if size > MAX_PIXELS * 4 || byte_count(width, height) != Some(size) {
                    return Err("invalid raw raster attachment dimensions or size".into());
                }
                let rgba = reader.raw(size)?.to_vec();
                Source::Raw {
                    width,
                    height,
                    rgba,
                }
            }
            2 => {
                if handles.len() != 1 {
                    return Err("decoded raster attachment expects one handle".into());
                }
                let decoded =
                    crate::effects::resolve_raster(handles[0], reader.u64()?, reader.u64()?)?;
                Source::Ready(Some(decoded))
            }
            mode => return Err(format!("invalid raster attachment mode {mode}")),
        };
        Ok(Self { key, source })
    }
}

#[derive(Default)]
pub(crate) struct Bridge {
    bindings: BTreeSet<Key>,
    assets: BTreeMap<Key, String>,
    /// Each job queued and not yet published: its revision and bytes.
    pending: BTreeMap<Job, (u64, usize)>,
    pending_bytes: usize,
    /// Attachments from turns since the last sync, in turn order.
    deferred: Vec<Attachment>,
    revision: u64,
    /// The newest revision queued since the last poll: the end of the
    /// batch being built.
    open: Option<u64>,
    /// The end revision of each batch not yet published, oldest first.
    batches: VecDeque<u64>,
    worker: Option<Worker>,
    /// The tree's structure revision and revision at the last sync.
    synced: Option<(u64, u64)>,
}

impl Bridge {
    /// Bind newly mounted raster nodes, follow asset changes and take the
    /// attachments of the turns since the last sync. Only the nodes the
    /// tree changed since then are checked (`Tree::changes`, which
    /// `App::flush` takes after this sync), so mounting R images costs
    /// O(R), and a sync with no image change visits nothing (effects-4,
    /// wire-5).
    pub(crate) fn sync(&mut self, tree: &Tree) -> Result<(Vec<Event>, Vec<Update>)> {
        let first = self.synced.is_none();
        let (removed, seen) = self.synced.unwrap_or((u64::MAX, 0));
        if removed != tree.removed_revision() {
            // Only a removal can drop a previously live node.
            if let Some(worker) = &self.worker {
                worker.retain(tree);
            }
            crate::work::add(
                Op::BridgeVisit,
                (self.bindings.len() + self.assets.len() + self.pending.len()) as u64,
            );
            self.bindings.retain(|key| tree.contains(*key));
            self.assets.retain(|key, _| tree.contains(*key));
            self.pending.retain(|job, _| tree.contains(job.key()));
            self.pending_bytes = self.pending.values().map(|(_, bytes)| bytes).sum();
            self.note_backlog();
        }
        self.synced = Some((tree.removed_revision(), tree.revision()));

        let mut events = Vec::new();
        let mut updates = Vec::new();
        if first || tree.revision() != seen {
            for key in self.candidates(tree, first) {
                let node = tree.node(key);
                if node.listens(BIND)
                    && !self.bindings.contains(&key)
                    && let Some((route, listener)) = tree.mounted_event(key, BIND)
                {
                    self.bindings.insert(key);
                    events.push(Event::Turn {
                        node: route,
                        handler: listener.handler,
                        payload: key.to_string().into_bytes(),
                    });
                }
                if matches!(&node.kind, Kind::Element(tag) if tag == ASSET_IMAGE_TAG) {
                    let name = node.attr("asset").unwrap_or("");
                    self.follow_asset(key, name, &mut updates)?;
                }
            }
        }
        for attachment in std::mem::take(&mut self.deferred) {
            if let Some(update) = self.attach(tree, attachment)? {
                updates.push(update);
            }
        }
        Ok((events, updates))
    }

    /// The live nodes changed since the last sync that may have gained a
    /// binding or changed asset, in key order. It walks the change set or
    /// the tree's image indexes, whichever is smaller, and counts what it
    /// walks.
    fn candidates(&self, tree: &Tree, first: bool) -> Vec<Key> {
        let changed = &tree.changes().changed;
        if !first && changed.len() <= self.bindings.len() + self.assets.len() {
            crate::work::add(Op::BridgeVisit, changed.len() as u64);
            return changed
                .iter()
                .copied()
                .filter(|&key| tree.contains(key))
                .collect();
        }
        let mut walked = 0;
        let mut keys: Vec<Key> = tree
            .listening(BIND)
            .chain(tree.tagged(ASSET_IMAGE_TAG))
            .inspect(|_| walked += 1)
            .filter(|key| first || changed.contains(key))
            .collect();
        crate::work::add(Op::BridgeVisit, walked);
        keys.sort_unstable();
        keys.dedup();
        keys
    }

    fn follow_asset(&mut self, key: Key, name: &str, updates: &mut Vec<Update>) -> Result<()> {
        if self.assets.get(&key).is_some_and(|old| old == name) {
            return Ok(());
        }
        self.assets.insert(key, name.into());
        if name.is_empty() {
            self.cancel(key);
            updates.push((key, None));
            return Ok(());
        }
        let root = std::env::current_exe()
            .map_err(|error| format!("cannot locate app assets: {error}"))?
            .with_file_name("assets");
        self.queue(
            Job::Source(key),
            Source::Asset {
                root,
                name: name.into(),
            },
        )
    }

    /// Keep a turn's attachment for the next sync, which follows the turn
    /// at once or, for turns that share a sync, at the end of the tick.
    pub(crate) fn defer(&mut self, attachment: Attachment) {
        self.deferred.push(attachment);
    }

    fn attach(&mut self, tree: &Tree, attachment: Attachment) -> Result<Option<Update>> {
        let Attachment { key, source } = attachment;
        if !tree.contains(key) || !self.bindings.contains(&key) {
            return Ok(None);
        }
        match source {
            Source::Ready(pixels) => {
                self.cancel(key);
                Ok(Some((key, pixels)))
            }
            _ => {
                // Keep showing the current picture until the worker has the
                // replacement ready; clearing it here blanked the image.
                self.queue(Job::Source(key), source)?;
                Ok(None)
            }
        }
    }

    fn cancel(&mut self, key: Key) {
        let job = Job::Source(key);
        self.unpend(job);
        if let Some(worker) = &self.worker {
            worker.cancel(job);
        }
    }

    pub(crate) fn resize(&mut self, key: Key, resize: Resize) -> Result<()> {
        self.queue(Job::Resize(key), Source::Resize(resize))
    }

    fn queue(&mut self, job: Job, source: Source) -> Result<()> {
        if self.worker.is_none() {
            self.worker = Some(Worker::start()?);
        }
        self.revision = self
            .revision
            .checked_add(1)
            .ok_or("raster revision counter exhausted")?;
        // Counted here, where only a poll removes pending work, so the
        // counts do not depend on how far the worker got.
        if self.unpend(job).is_some() {
            crate::work::count(Op::RasterDropped);
        }
        let bytes = source.queued_bytes();
        if self.pending.len() >= PRESSURE_JOBS || self.pending_bytes + bytes > PRESSURE_BYTES {
            crate::work::count(Op::RasterBacklog);
        }
        self.pending.insert(job, (self.revision, bytes));
        self.pending_bytes += bytes;
        self.note_backlog();
        self.worker
            .as_ref()
            .unwrap()
            .queue(job, self.revision, source);
        crate::work::count(Op::RasterQueued);
        self.open = Some(self.revision);
        Ok(())
    }

    /// Forget pending `job`, returning its revision.
    fn unpend(&mut self, job: Job) -> Option<u64> {
        let (revision, bytes) = self.pending.remove(&job)?;
        self.pending_bytes -= bytes;
        self.note_backlog();
        Some(revision)
    }

    /// Publish the pending job count for the observatory's samples.
    #[inline]
    fn note_backlog(&self) {
        crate::observe::GAUGES.raster_backlog.store(
            self.pending.len() as u64,
            std::sync::atomic::Ordering::Relaxed,
        );
    }

    /// Take the images of every batch the worker has finished. The jobs
    /// queued since the last poll close a batch.
    pub(crate) fn poll(&mut self) -> Result<(Vec<Update>, Vec<ResizeUpdate>)> {
        let Some(worker) = &self.worker else {
            return Ok((Vec::new(), Vec::new()));
        };
        if let Some(end) = self.open.take() {
            self.batches.push_back(end);
        }
        let ready = worker.take(&mut self.batches);
        let mut sources = Vec::new();
        let mut resized = Vec::new();
        let mut error = None;
        for (job, (revision, result)) in ready {
            if self.pending.get(&job).map(|(pending, _)| *pending) == Some(revision) {
                self.unpend(job);
                if error.is_none() {
                    match result {
                        Ok(Prepared::Source(pixels)) => sources.push((job.key(), Some(pixels))),
                        Ok(Prepared::Resize(source, image)) => resized.push(ResizeUpdate {
                            key: job.key(),
                            source,
                            image,
                        }),
                        Err(err) => error = Some(err),
                    }
                }
            }
        }
        if let Some(err) = error {
            return Err(err);
        }
        Ok((sources, resized))
    }

    /// No image is waiting for the worker or for publication.
    pub(crate) fn ready(&self) -> bool {
        self.pending.is_empty() && self.deferred.is_empty()
    }
}

#[derive(Default)]
struct Mailbox {
    closing: bool,
    /// Latest asset decoder registered on the UI thread.
    decoder: Option<AssetDecoder>,
    /// Waiting jobs by revision, so the worker takes the oldest first.
    queued: BTreeMap<u64, (Job, Source)>,
    /// The revision of each waiting job. A job waits at most once.
    index: BTreeMap<Job, u64>,
    /// The revision the worker is preparing.
    running: Option<u64>,
    completed: BTreeMap<Job, (u64, Result<Prepared>)>,
    /// When the oldest unpublished result arrived.
    since: Option<Instant>,
}

impl Mailbox {
    /// Remove `job` from the queue, and say whether it was waiting.
    fn unqueue(&mut self, job: Job) -> bool {
        let Some(revision) = self.index.remove(&job) else {
            return false;
        };
        self.queued.remove(&revision);
        true
    }

    /// The oldest revision still waiting or being prepared.
    fn outstanding(&self) -> u64 {
        let queued = self.queued.keys().next().copied().unwrap_or(u64::MAX);
        queued.min(self.running.unwrap_or(u64::MAX))
    }
}

struct Worker {
    shared: Arc<(Mutex<Mailbox>, Condvar)>,
    thread: Option<std::thread::JoinHandle<()>>,
}

impl Worker {
    fn start() -> Result<Self> {
        let initial = Mailbox {
            decoder: raster::decoders().map(|(asset, _)| asset),
            ..Mailbox::default()
        };
        let shared = Arc::new((Mutex::new(initial), Condvar::new()));
        let mailbox = Arc::clone(&shared);
        let thread = std::thread::Builder::new()
            .name("roc-image-prepare".into())
            .spawn(move || work(&mailbox))
            .map_err(|error| format!("cannot start the image worker: {error}"))?;
        Ok(Self {
            shared,
            thread: Some(thread),
        })
    }

    fn retain(&self, tree: &Tree) {
        let mut mailbox = self.shared.0.lock().unwrap();
        let state = &mut *mailbox;
        state.queued.retain(|_, (job, _)| tree.contains(job.key()));
        state.index.retain(|job, _| tree.contains(job.key()));
        state.completed.retain(|job, _| tree.contains(job.key()));
        if state.completed.is_empty() {
            state.since = None;
        }
    }

    fn cancel(&self, job: Job) {
        let mut state = self.shared.0.lock().unwrap();
        state.unqueue(job);
        state.completed.remove(&job);
        if state.completed.is_empty() {
            state.since = None;
        }
    }

    /// Queue `job`, replacing its waiting or unpublished older input.
    fn queue(&self, job: Job, revision: u64, source: Source) {
        let (state, ready) = &*self.shared;
        let mut state = state.lock().unwrap();
        // Refresh the UI-thread codec registration in case it ran after start.
        if let Some((asset, _)) = raster::decoders() {
            state.decoder = Some(asset);
        }
        // The worker drops a result whose job is queued again.
        state.unqueue(job);
        state.completed.remove(&job);
        if state.completed.is_empty() {
            state.since = None;
        }
        state.index.insert(job, revision);
        state.queued.insert(revision, (job, source));
        ready.notify_one();
    }

    /// The results of every finished batch in `batches`, or everything
    /// finished once a result has waited `PUBLISH_AFTER`.
    fn take(&self, batches: &mut VecDeque<u64>) -> Vec<(Job, (u64, Result<Prepared>))> {
        let mut state = self.shared.0.lock().unwrap();
        let outstanding = state.outstanding();
        let mut through = None;
        while let Some(&end) = batches.front()
            && end < outstanding
        {
            through = Some(end);
            batches.pop_front();
        }
        if state
            .since
            .is_some_and(|since| since.elapsed() >= PUBLISH_AFTER)
        {
            through = Some(u64::MAX);
        }
        let Some(through) = through else {
            return Vec::new();
        };
        let (ready, later): (BTreeMap<_, _>, BTreeMap<_, _>) = std::mem::take(&mut state.completed)
            .into_iter()
            .partition(|(_, (revision, _))| *revision <= through);
        state.since = (!later.is_empty()).then(Instant::now);
        state.completed = later;
        ready.into_iter().collect()
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        {
            let (state, ready) = &*self.shared;
            let mut state = state.lock().unwrap();
            state.closing = true;
            state.queued.clear();
            state.index.clear();
            state.completed.clear();
            ready.notify_one();
        }
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

type Digest = (u32, u32, [u8; 32]);

fn work((mailbox, ready): &(Mutex<Mailbox>, Condvar)) {
    let mut rasters = BTreeMap::<Digest, Weak<Pixels>>::new();
    let mut assets = BTreeMap::<(PathBuf, String), Weak<Pixels>>::new();
    // The weak source keeps the allocation identity unique while the cache entry lives.
    let mut scaled = BTreeMap::<(usize, u32, u32), (Weak<Pixels>, Weak<Pixels>)>::new();
    let mut since_prune = 0;
    // Whether this thread has prepared a job since it last flushed its
    // observatory records.
    let mut prepared = false;
    loop {
        let (revision, job, source, decoder) = {
            let mut state = mailbox.lock().unwrap();
            if prepared && state.queued.is_empty() {
                // The batch is done: hand its records over before waiting.
                drop(state);
                crate::observe::flush_thread();
                state = mailbox.lock().unwrap();
            }
            while state.queued.is_empty() && !state.closing {
                state = ready.wait(state).unwrap();
            }
            if state.closing {
                return;
            }
            let (revision, (job, source)) = state.queued.pop_first().unwrap();
            state.index.remove(&job);
            state.running = Some(revision);
            (revision, job, source, state.decoder)
        };
        // Drop dead cache entries once per cache-sized run of jobs, so a
        // large batch does not rescan the caches for every image. A dead
        // entry only misses, and is replaced.
        since_prune += 1;
        if since_prune >= (rasters.len() + assets.len() + scaled.len()).max(64) {
            since_prune = 0;
            rasters.retain(|_, value| value.strong_count() > 0);
            assets.retain(|_, value| value.strong_count() > 0);
            scaled
                .retain(|_, (source, image)| source.strong_count() > 0 && image.strong_count() > 0);
        }
        prepared = true;
        let span = crate::work::span_with(crate::work::Span::RasterDecode, revision);
        let pixels = match source {
            Source::Raw {
                width,
                height,
                rgba,
            } => {
                let digest = crate::win32::crypto::sha256(&rgba).map(|hash| (width, height, hash));
                if let Some(pixels) = digest
                    .as_ref()
                    .and_then(|id| rasters.get(id))
                    .and_then(Weak::upgrade)
                {
                    Ok(Prepared::Source(pixels))
                } else {
                    Pixels::from_rgba(width, height, rgba)
                        .map(Arc::new)
                        .inspect(|pixels| {
                            if let Some(digest) = digest {
                                rasters.insert(digest, Arc::downgrade(pixels));
                            }
                        })
                        .map(Prepared::Source)
                }
            }
            Source::Asset { root, name } => {
                let key = (root, name);
                if let Some(pixels) = assets.get(&key).and_then(Weak::upgrade) {
                    Ok(Prepared::Source(pixels))
                } else {
                    decoder
                        .ok_or_else(|| "packaged images require Win.Features.image_codecs!".into())
                        .and_then(|decode| decode(&key.0, &key.1))
                        .inspect(|pixels| {
                            assets.insert(key, Arc::downgrade(pixels));
                        })
                        .map(Prepared::Source)
                }
            }
            Source::Resize(Resize {
                source,
                size: (width, height),
            }) => {
                let id = (Arc::as_ptr(&source) as usize, width, height);
                let image = if let Some(pixels) =
                    scaled.get(&id).and_then(|(_, image)| image.upgrade())
                {
                    Ok(pixels)
                } else {
                    source
                        .resize(width, height)
                        .map(Arc::new)
                        .inspect(|pixels| {
                            scaled.insert(id, (Arc::downgrade(&source), Arc::downgrade(pixels)));
                        })
                };
                image.map(|image| Prepared::Resize(source, image))
            }
            Source::Ready(_) => unreachable!("ready image attached on the window thread"),
        };
        drop(span);
        let mut state = mailbox.lock().unwrap();
        state.running = None;
        // A newer input queued meanwhile replaces this result.
        if !state.closing && !state.index.contains_key(&job) {
            state.completed.insert(job, (revision, pixels));
            state.since.get_or_insert_with(Instant::now);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::oracle::scale::{CONSTANT, LINEAR, assert_scales};
    use crate::wire_builder::Commands;
    use crate::work::{Work, measure};

    /// `n` plain texts plus one raster-bound image and one asset image
    /// with no asset, so syncing never starts the worker.
    fn gallery(n: usize) -> Tree {
        let mut tree = Tree::new();
        let mut batch = Commands::new();
        batch.element(1, 0, 0, "ui-vstack");
        for i in 0..n as u32 {
            batch.element(10 + i, 1, 0, "ui-text");
        }
        batch
            .element(2, 1, 0, "ui-image")
            .listen(2, 5, BIND)
            .element(3, 1, 0, "ui-asset-image");
        batch.apply(&mut tree).unwrap();
        tree
    }

    // effects-4 / wire-5: every apply scans the whole tree for bindings.
    #[test]
    fn unrelated_change_syncs_rasters_in_constant_work() {
        let points = assert_scales("bridge visits per unrelated batch", 200, CONSTANT, |n| {
            let mut tree = gallery(n);
            let mut bridge = Bridge::default();
            let (events, updates) = bridge.sync(&tree).unwrap();
            assert_eq!((events.len(), updates.len()), (1, 1));
            let mut total = 0;
            for round in 0..4 {
                Commands::new()
                    .attr(10, "text", Some(&round.to_string()))
                    .apply(&mut tree)
                    .unwrap();
                let ((events, updates), work) = measure(|| bridge.sync(&tree).unwrap());
                assert!(events.is_empty() && updates.is_empty());
                total += work.get(Op::BridgeVisit);
            }
            total
        });
        if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
            eprintln!("bridge visits: {points:?}");
        }
    }

    // A new image binds once and an asset change updates once, however
    // the tree grows around them.
    #[test]
    fn bindings_and_assets_follow_the_tree() {
        let mut tree = gallery(3);
        let mut bridge = Bridge::default();
        let (events, updates) = bridge.sync(&tree).unwrap();
        assert!(matches!(&events[..], [Event::Turn { handler: 5, .. }]));
        assert_eq!(updates.len(), 1);
        let first = tree.key(2).unwrap();
        Commands::new()
            .element(4, 1, 0, "ui-image")
            .listen(4, 6, BIND)
            .remove(2)
            .apply(&mut tree)
            .unwrap();
        let (events, updates) = bridge.sync(&tree).unwrap();
        assert!(matches!(&events[..], [Event::Turn { handler: 6, .. }]));
        assert!(updates.is_empty());
        assert!(!bridge.bindings.contains(&first));
        Commands::new().remove(3).apply(&mut tree).unwrap();
        bridge.sync(&tree).unwrap();
        assert!(bridge.assets.is_empty());
    }

    #[test]
    fn attachment_reads_empty_raw_and_rejects_invalid_modes() {
        let mut clear = Vec::new();
        clear.extend_from_slice(&18u64.to_le_bytes());
        clear.push(0);
        let parsed = Attachment::read(&[], &mut Reader::new(&clear)).unwrap();
        assert_eq!(parsed.key, 18);
        assert!(matches!(parsed.source, Source::Ready(None)));

        let mut raw_bytes = Vec::new();
        raw_bytes.extend_from_slice(&29u64.to_le_bytes());
        raw_bytes.push(1);
        raw_bytes.extend_from_slice(&4u32.to_le_bytes());
        raw_bytes.extend_from_slice(&2u32.to_le_bytes());
        raw_bytes.extend_from_slice(&32u32.to_le_bytes());
        raw_bytes.extend(vec![7u8; 32]);
        let parsed = Attachment::read(&[], &mut Reader::new(&raw_bytes)).unwrap();
        assert_eq!(parsed.key, 29);
        assert!(matches!(
            parsed.source,
            Source::Raw {
                width: 4,
                height: 2,
                ..
            }
        ));

        let mut bad = Vec::new();
        bad.extend_from_slice(&1u64.to_le_bytes());
        bad.push(9);
        assert!(Attachment::read(&[], &mut Reader::new(&bad)).is_err());
    }

    /// `n` raster-bound images, as `Ui.image` mounts them.
    fn images(n: usize) -> Tree {
        let mut tree = Tree::new();
        let mut batch = Commands::new();
        batch.element(1, 0, 0, "ui-vstack");
        for i in 0..n as u32 {
            batch
                .element(100 + 2 * i, 1, 0, "ui-image")
                .element(101 + 2 * i, 100 + 2 * i, 0, "ui-image-raster")
                .listen(101 + 2 * i, 5, BIND);
        }
        batch.apply(&mut tree).unwrap();
        tree
    }

    fn raw(key: Key, shade: u8) -> Attachment {
        Attachment {
            key,
            source: Source::Raw {
                width: 1,
                height: 1,
                rgba: vec![shade, 0, 0, 255],
            },
        }
    }

    /// Sync as `App::flush` does: the tree's changes go after the sync.
    fn flush(bridge: &mut Bridge, tree: &mut Tree) -> (Vec<Event>, Vec<Update>) {
        let synced = bridge.sync(tree).unwrap();
        tree.take_changes();
        synced
    }

    /// Poll until no image is pending, and return each poll's updates.
    fn settle(bridge: &mut Bridge) -> Vec<Vec<Update>> {
        let begin = Instant::now();
        let mut published = Vec::new();
        while !bridge.ready() {
            let (sources, _) = bridge.poll().unwrap();
            if !sources.is_empty() {
                published.push(sources);
            }
            assert!(begin.elapsed() < Duration::from_secs(20));
            std::thread::sleep(Duration::from_millis(1));
        }
        published
    }

    /// A worker with no thread, so a test decides when each job finishes.
    fn idle_worker() -> Worker {
        Worker {
            shared: Arc::new((Mutex::new(Mailbox::default()), Condvar::new())),
            thread: None,
        }
    }

    /// Finish the oldest waiting job, as the worker thread does.
    fn finish_one(worker: &Worker) {
        let mut state = worker.shared.0.lock().unwrap();
        let (revision, (job, _)) = state.queued.pop_first().unwrap();
        state.index.remove(&job);
        let pixels = Pixels::from_rgba(1, 1, vec![0; 4]).map(Arc::new);
        state
            .completed
            .insert(job, (revision, pixels.map(Prepared::Source)));
        state.since.get_or_insert_with(Instant::now);
    }

    fn one_pixel() -> Source {
        Source::Raw {
            width: 1,
            height: 1,
            rgba: vec![0; 4],
        }
    }

    // effects-4 / wire-5: every sync walked every bound image, and each
    // image's bind turn synced, so mounting R images cost (R + 2) * R
    // visits (288, 1088 and 4224 at 16, 32 and 64 in the images bench).
    // Now a sync checks only what the tree changed.
    #[test]
    fn mounting_images_visits_each_once() {
        assert_scales("bridge visits to mount images", 64, LINEAR, |n| {
            let mut tree = images(n);
            let mut bridge = Bridge::default();
            let start = Work::now();
            let (events, _) = flush(&mut bridge, &mut tree);
            assert_eq!(events.len(), n);
            // Each bind turn answers with its attachment and syncs alone.
            let keys: Vec<Key> = tree.listening(BIND).collect();
            for (i, key) in keys.into_iter().enumerate() {
                bridge.defer(raw(key, i as u8));
                flush(&mut bridge, &mut tree);
            }
            let visits = Work::since(start).get(Op::BridgeVisit);
            assert!(!settle(&mut bridge).is_empty());
            visits
        });
    }

    // A later mount of one more image visits only the new image, with no
    // removal sweep because nothing was removed.
    #[test]
    fn a_new_image_costs_its_own_visit() {
        assert_scales("bridge visits to add one image", 64, CONSTANT, |n| {
            let mut tree = images(n);
            let mut bridge = Bridge::default();
            flush(&mut bridge, &mut tree);
            Commands::new()
                .element(9, 1, 0, "ui-image")
                .element(10, 9, 0, "ui-image-raster")
                .listen(10, 6, BIND)
                .apply(&mut tree)
                .unwrap();
            let ((events, _), work) = measure(|| flush(&mut bridge, &mut tree));
            assert!(matches!(&events[..], [Event::Turn { handler: 6, .. }]));
            work.get(Op::BridgeVisit)
        });
    }

    // "Too much pending image work" failed an app whose batch updated more
    // than 64 images. Now nothing is refused: past 64 waiting jobs each
    // job counts raster-backlog, and a newer input for an image replaces
    // its older one.
    #[test]
    fn the_queue_takes_any_volume_and_keeps_the_latest_input() {
        let mut bridge = Bridge {
            worker: Some(idle_worker()),
            ..Bridge::default()
        };
        let ((), work) = measure(|| {
            for _ in 0..3 {
                for key in 0..1000 {
                    bridge.queue(Job::Source(key), one_pixel()).unwrap();
                }
            }
        });
        assert_eq!((bridge.pending.len(), bridge.pending_bytes), (1000, 4000));
        let state = bridge.worker.as_ref().unwrap().shared.0.lock().unwrap();
        assert_eq!(state.queued.len(), 1000);
        assert!(state.index.values().all(|&revision| revision > 2000));
        assert_eq!(work.get(Op::RasterQueued), 3000);
        assert_eq!(work.get(Op::RasterDropped), 2000);
        assert_eq!(work.get(Op::RasterBacklog), 3000 - 64);
    }

    // Completions were published by timing, so one batch landed in one
    // to several syncs. Now a batch publishes once the worker finished all
    // of it, and a result that waits too long publishes anyway.
    #[test]
    fn a_batch_publishes_when_it_is_finished() {
        let worker = idle_worker();
        let mut batches = VecDeque::from([3, 5]);
        for revision in 1..=5 {
            worker.queue(Job::Source(revision), revision as u64, one_pixel());
        }
        let take = |batches: &mut VecDeque<u64>| -> Vec<Job> {
            worker
                .take(batches)
                .into_iter()
                .map(|(job, _)| job)
                .collect()
        };
        finish_one(&worker);
        finish_one(&worker);
        assert!(take(&mut batches).is_empty());
        finish_one(&worker);
        assert!(take(&mut batches) == [1, 2, 3].map(Job::Source));
        assert_eq!(batches, [5]);
        finish_one(&worker);
        assert!(take(&mut batches).is_empty());
        worker.shared.0.lock().unwrap().since = Instant::now().checked_sub(PUBLISH_AFTER);
        assert!(take(&mut batches) == [Job::Source(4)]);
    }

    // Each image publishes once, with its latest input, however many
    // inputs one batch gave it and however the worker's timing falls.
    #[test]
    fn every_image_publishes_once_with_its_latest_input() {
        let mut tree = images(200);
        let mut bridge = Bridge::default();
        flush(&mut bridge, &mut tree);
        let keys: Vec<Key> = tree.listening(BIND).collect();
        for shade in 1..=3 {
            for &key in &keys {
                bridge.defer(raw(key, shade));
            }
        }
        let (_, work) = measure(|| flush(&mut bridge, &mut tree));
        assert_eq!(work.get(Op::RasterQueued), 600);
        assert_eq!(work.get(Op::RasterDropped), 400);
        let published = settle(&mut bridge);
        assert_eq!(published.len(), 1);
        let shown: BTreeMap<Key, u8> = published[0]
            .iter()
            .map(|(key, pixels)| (*key, pixels.as_ref().unwrap().bgra[2]))
            .collect();
        assert_eq!(shown.len(), keys.len());
        assert!(shown.values().all(|&red| red == 3), "{shown:?}");
    }

    // A batch with no tree change visits no image.
    #[test]
    fn an_attachment_alone_visits_nothing() {
        let mut tree = images(100);
        let mut bridge = Bridge::default();
        flush(&mut bridge, &mut tree);
        let key = tree.listening(BIND).next().unwrap();
        bridge.defer(raw(key, 9));
        let (_, work) = measure(|| flush(&mut bridge, &mut tree));
        assert_eq!(work.get(Op::BridgeVisit), 0);
        assert_eq!(settle(&mut bridge).len(), 1);
    }

    #[test]
    fn clearing_last_completed_result_resets_stale_since_timestamp() {
        let mut tree = images(1);
        let mut bridge = Bridge {
            worker: Some(idle_worker()),
            ..Bridge::default()
        };
        flush(&mut bridge, &mut tree);
        let key = tree.listening(BIND).next().unwrap();

        // Finish a job and backdate `since` past PUBLISH_AFTER, then cancel it.
        bridge.queue(Job::Source(key), one_pixel()).unwrap();
        finish_one(bridge.worker.as_ref().unwrap());
        bridge
            .worker
            .as_ref()
            .unwrap()
            .shared
            .0
            .lock()
            .unwrap()
            .since = Instant::now().checked_sub(PUBLISH_AFTER);
        bridge.cancel(key);
        assert!(
            bridge
                .worker
                .as_ref()
                .unwrap()
                .shared
                .0
                .lock()
                .unwrap()
                .since
                .is_none()
        );

        // Superseding the sole completed result must also clear `since`.
        bridge.queue(Job::Source(key), one_pixel()).unwrap();
        finish_one(bridge.worker.as_ref().unwrap());
        bridge
            .worker
            .as_ref()
            .unwrap()
            .shared
            .0
            .lock()
            .unwrap()
            .since = Instant::now().checked_sub(PUBLISH_AFTER);
        bridge.queue(Job::Source(key), one_pixel()).unwrap();
        assert!(
            bridge
                .worker
                .as_ref()
                .unwrap()
                .shared
                .0
                .lock()
                .unwrap()
                .since
                .is_none()
        );

        // Removing the node via `sync` must also clear `since`.
        finish_one(bridge.worker.as_ref().unwrap());
        bridge
            .worker
            .as_ref()
            .unwrap()
            .shared
            .0
            .lock()
            .unwrap()
            .since = Instant::now().checked_sub(PUBLISH_AFTER);
        Commands::new().remove(100).apply(&mut tree).unwrap();
        flush(&mut bridge, &mut tree);
        assert!(
            bridge
                .worker
                .as_ref()
                .unwrap()
                .shared
                .0
                .lock()
                .unwrap()
                .since
                .is_none()
        );
        assert_eq!((bridge.pending.len(), bridge.pending_bytes), (0, 0));
    }

    #[test]
    fn poll_error_still_unpends_all_taken_jobs_and_bytes() {
        let mut bridge = Bridge {
            worker: Some(idle_worker()),
            ..Bridge::default()
        };
        bridge.queue(Job::Source(1), one_pixel()).unwrap();
        bridge.queue(Job::Source(2), one_pixel()).unwrap();
        assert_eq!((bridge.pending.len(), bridge.pending_bytes), (2, 8));

        {
            let mut state = bridge.worker.as_ref().unwrap().shared.0.lock().unwrap();
            let (rev1, (job1, _)) = state.queued.pop_first().unwrap();
            state.index.remove(&job1);
            let (rev2, (job2, _)) = state.queued.pop_first().unwrap();
            state.index.remove(&job2);
            state
                .completed
                .insert(job1, (rev1, Err("simulated decode failure".into())));
            let ok_pixels = Pixels::from_rgba(1, 1, vec![0; 4]).map(Arc::new);
            state
                .completed
                .insert(job2, (rev2, ok_pixels.map(Prepared::Source)));
            state.since.get_or_insert_with(Instant::now);
        }

        assert!(bridge.poll().is_err());
        assert_eq!((bridge.pending.len(), bridge.pending_bytes), (0, 0));
        assert!(bridge.ready());
    }
}
