//! The little-endian Roc signals command stream and its retained node tree.

use crate::media_query::{MediaSnapshot, ParsedMediaQuery};
use crate::{Result, regional::Snapshot};
use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

static NODES_REMOVED_TOTAL: AtomicU64 = AtomicU64::new(0);
static NODES_KEPT_TOTAL: AtomicU64 = AtomicU64::new(0);

#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) fn nodes_removed_total() -> u64 {
    NODES_REMOVED_TOTAL.load(Ordering::Relaxed)
}

#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) fn nodes_kept_total() -> u64 {
    NODES_KEPT_TOTAL.load(Ordering::Relaxed)
}

#[cfg(test)]
#[derive(Default)]
pub(crate) struct RemovedCounter {
    removed: AtomicU64,
    kept: AtomicU64,
}

#[cfg(not(test))]
struct RemovedCounter;

/// Drop-counted guard attached to `Node`s when removed from `Tree`.
/// Any copy still alive past clean shutdown keeps `kept > 0`.
struct RemovedToken(Option<Arc<RemovedCounter>>);

impl RemovedToken {
    fn new(counter: Option<&Arc<RemovedCounter>>) -> Self {
        match counter {
            #[cfg(test)]
            Some(c) => {
                c.removed.fetch_add(1, Ordering::Relaxed);
                c.kept.fetch_add(1, Ordering::Relaxed);
                Self(Some(Arc::clone(c)))
            }
            _ => {
                NODES_REMOVED_TOTAL.fetch_add(1, Ordering::Relaxed);
                NODES_KEPT_TOTAL.fetch_add(1, Ordering::Relaxed);
                Self(None)
            }
        }
    }
}

impl Clone for RemovedToken {
    fn clone(&self) -> Self {
        match &self.0 {
            #[cfg(test)]
            Some(c) => {
                c.kept.fetch_add(1, Ordering::Relaxed);
                Self(Some(Arc::clone(c)))
            }
            _ => {
                NODES_KEPT_TOTAL.fetch_add(1, Ordering::Relaxed);
                Self(None)
            }
        }
    }
}

impl Drop for RemovedToken {
    fn drop(&mut self) {
        match &self.0 {
            #[cfg(test)]
            Some(c) => {
                c.kept.fetch_sub(1, Ordering::Relaxed);
            }
            _ => {
                NODES_KEPT_TOTAL.fetch_sub(1, Ordering::Relaxed);
            }
        }
    }
}

/// Listener removed by Protocol 28 `UNLISTEN` (opcode `38`) so the host
/// can clear per-listener UI state and drop stale queued events.
#[cfg_attr(not(windows), allow(dead_code))]
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct RemovedListener {
    pub(crate) key: Key,
    pub(crate) id: Option<u32>,
    pub(crate) route: Option<u32>,
    pub(crate) name: String,
    pub(crate) listener: Listener,
}

#[cfg(windows)]
pub(crate) const VERSION: u32 = 28;
#[cfg(windows)]
pub(crate) const EFFECT_NODE: u32 = u32::MAX;
const MAX_DEPTH: usize = 256;

pub(crate) struct Reader<'a> {
    bytes: &'a [u8],
}

impl<'a> Reader<'a> {
    pub(crate) fn new(bytes: &'a [u8]) -> Self {
        Self { bytes }
    }

    pub(crate) fn done(&self) -> bool {
        self.bytes.is_empty()
    }

    /// The bytes not read yet.
    pub(crate) fn rest(&self) -> &'a [u8] {
        self.bytes
    }

    pub(crate) fn raw(&mut self, len: usize) -> Result<&'a [u8]> {
        let (bytes, rest) = self
            .bytes
            .split_at_checked(len)
            .ok_or("truncated wire data")?;
        self.bytes = rest;
        Ok(bytes)
    }

    pub(crate) fn u8(&mut self) -> Result<u8> {
        Ok(self.raw(1)?[0])
    }

    pub(crate) fn u16(&mut self) -> Result<u16> {
        Ok(u16::from_le_bytes(self.raw(2)?.try_into().unwrap()))
    }

    pub(crate) fn u32(&mut self) -> Result<u32> {
        Ok(u32::from_le_bytes(self.raw(4)?.try_into().unwrap()))
    }

    #[cfg(windows)]
    pub(crate) fn u64(&mut self) -> Result<u64> {
        Ok(u64::from_le_bytes(self.raw(8)?.try_into().unwrap()))
    }

    #[cfg(windows)]
    pub(crate) fn i64(&mut self) -> Result<i64> {
        Ok(i64::from_le_bytes(self.raw(8)?.try_into().unwrap()))
    }

    pub(crate) fn string(&mut self) -> Result<&'a str> {
        let len = self.u32()? as usize;
        std::str::from_utf8(self.raw(len)?).map_err(|_| "invalid UTF-8 in wire data".into())
    }

    pub(crate) fn str(&mut self) -> Result<String> {
        self.string().map(str::to_owned)
    }

    fn name(&mut self) -> Result<String> {
        if self.u8()? == 4 {
            self.str()?;
        }
        self.str()?;
        self.str()
    }

    fn presence(&mut self) -> Result<Option<String>> {
        match self.u8()? {
            0 => Ok(None),
            1 => Ok(Some(self.str()?)),
            flag => Err(format!("unknown attribute presence {flag}")),
        }
    }
}

/// With `ROC_HOST_WIRE_CORPUS=<dir>`, the host appends every view command
/// it applies to `<dir>/wire-<pid>.bin`, so spec runs can seed the fuzz
/// corpus in `host/fuzz/corpus/wire_commands/`. Off, it costs one check of
/// a `OnceLock`.
#[cfg(windows)]
pub(crate) fn record_command(command: &[u8]) {
    if !crate::win32::resources::allow_corpus_recording() {
        return;
    }
    use std::io::Write;
    use std::sync::{Mutex, OnceLock};
    static SINK: OnceLock<Option<Mutex<std::fs::File>>> = OnceLock::new();
    let sink = SINK.get_or_init(|| {
        let dir = std::env::var_os("ROC_HOST_WIRE_CORPUS")?;
        let path = std::path::Path::new(&dir).join(format!("wire-{}.bin", std::process::id()));
        std::fs::File::create(path).ok().map(Mutex::new)
    });
    if let Some(file) = sink
        && let Ok(mut file) = file.lock()
    {
        let _ = file.write_all(command);
    }
}

pub(crate) fn enabled_flag(value: &str) -> bool {
    value.is_empty() || value == "true" || value == "1"
}

pub(crate) fn service_answer(ends: bool, tag: u16, handles: usize, body: &[u8]) -> Vec<u8> {
    let mut payload = Vec::with_capacity(12 + body.len());
    payload.push(32);
    payload.push(u8::from(ends));
    payload.extend_from_slice(&tag.to_le_bytes());
    payload.extend_from_slice(&(handles as u32).to_le_bytes());
    payload.extend_from_slice(&(body.len() as u32).to_le_bytes());
    payload.extend_from_slice(body);
    payload
}

/// A timer or interval firing that sampled the wall clock.
const CLOCK_TICK: u16 = 5;
/// A timer or interval firing whose wall clock was outside signed Unix
/// milliseconds. An interval keeps running after one.
const CLOCK_UNAVAILABLE: u16 = 84;

pub(crate) fn timer_tick(now: i64, recurring: bool) -> Vec<u8> {
    service_answer(!recurring, CLOCK_TICK, 0, &now.to_le_bytes())
}

pub(crate) fn clock_unavailable(recurring: bool) -> Vec<u8> {
    service_answer(!recurring, CLOCK_UNAVAILABLE, 0, &[])
}

pub(crate) fn put_str(bytes: &mut Vec<u8>, text: &str) {
    bytes.extend_from_slice(&(text.len() as u32).to_le_bytes());
    bytes.extend_from_slice(text.as_bytes());
}

/// Maximum declared worker memory budget in MiB (1 TiB).
pub(crate) const MAX_WORKER_BUDGET_MIB: u32 = 1_048_576;
/// Maximum number of declared environment variables (section 12).
pub(crate) const MAX_ENV_VARS: usize = 64;
/// Maximum UTF-8 byte length of a declared environment variable name.
pub(crate) const MAX_ENV_KEY_BYTES: usize = 256;
/// Maximum UTF-8 byte length of a declared environment variable value.
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) const MAX_ENV_VALUE_BYTES: usize = 32_768;

#[derive(Clone, Default)]
pub(crate) struct Declarations {
    pub(crate) local_keys: Vec<String>,
    pub(crate) media_queries: Vec<String>,
    pub(crate) zone_days: u16,
    pub(crate) session_keys: Vec<String>,
    pub(crate) env_vars: Vec<String>,
    pub(crate) startup: Vec<u8>,
    /// Declared worker memory budget in MiB, or 0 for `Auto` (section 15).
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) worker_budget_mib: u32,
    /// Declared custom URL scheme allowlist (section 16).
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) url_schemes: host_desktop::launch::SchemeAllowlist,
    /// Whether cold/warm Explorer launch file arguments are accepted (section 16).
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) accept_launch_files: bool,
}

impl Declarations {
    pub(crate) fn decode(bytes: &[u8]) -> Result<Self> {
        let mut out = Self::default();
        let mut reader = Reader::new(bytes);
        for expected in [2, 6, 10, 11, 12, 14] {
            let tag = reader.u8()?;
            let len = reader.u32()? as usize;
            let section = reader.raw(len)?;
            let mut body = Reader::new(section);
            if tag != expected {
                return Err(format!("expected declaration {expected}, got {tag}"));
            }
            match tag {
                2 => out.local_keys = read_strings(&mut body)?,
                6 => out.media_queries = read_strings(&mut body)?,
                10 => out.zone_days = body.u16()?,
                11 => out.session_keys = read_strings(&mut body)?,
                12 => out.env_vars = read_env_vars(&mut body)?,
                14 => {
                    out.startup = section.to_vec();
                    continue;
                }
                _ => unreachable!(),
            }
            if !body.done() {
                return Err(format!("unread data in declaration {tag}"));
            }
        }
        while !reader.done() {
            let tag = reader.u8()?;
            let len = reader.u32()? as usize;
            let section = reader.raw(len)?;
            let mut body = Reader::new(section);
            match tag {
                15 => {
                    let mib = body.u32()?;
                    if !body.done() {
                        return Err("unread data in declaration 15".into());
                    }
                    if mib > MAX_WORKER_BUDGET_MIB {
                        return Err(format!(
                            "worker budget {mib} MiB exceeds {MAX_WORKER_BUDGET_MIB} MiB (1 TiB)"
                        ));
                    }
                    out.worker_budget_mib = mib;
                }
                16 => {
                    let schemes = read_strings(&mut body)?;
                    let flag = body.u8()?;
                    if flag > 1 {
                        return Err(format!(
                            "invalid accept_launch_files flag {flag} in declaration 16"
                        ));
                    }
                    if !body.done() {
                        return Err("unread data in declaration 16".into());
                    }
                    out.url_schemes = host_desktop::launch::SchemeAllowlist::from_declared(schemes)
                        .map_err(|err| format!("invalid url_schemes in declaration 16: {err}"))?;
                    out.accept_launch_files = flag == 1;
                }
                other => return Err(format!("unexpected declaration section {other}")),
            }
        }
        Ok(out)
    }

    fn environment_core(
        &self,
        snapshot: &Snapshot,
        media: &MediaSnapshot,
        launch_url: Option<&str>,
        mut lookup: impl FnMut(bool, &str) -> Option<String>,
        env_lookup: impl FnMut(&str) -> Option<String>,
    ) -> Vec<u8> {
        let mut result = Vec::new();
        let mut url = Vec::new();
        put_str(&mut url, launch_url.unwrap_or("/"));
        put_section(&mut result, 1, &url);
        put_section(
            &mut result,
            2,
            &storage_pairs(&self.local_keys, |key| lookup(false, key)),
        );
        put_section(&mut result, 3, &[1]);
        put_section(&mut result, 4, &[1]);
        let media_flags: Vec<u8> = self
            .media_queries
            .iter()
            .map(|q| u8::from(ParsedMediaQuery::parse(q).matches(media)))
            .collect();
        put_section(&mut result, 6, &media_flags);
        put_section(&mut result, 7, &snapshot.now.to_le_bytes());
        put_section(&mut result, 8, &snapshot.seed);
        let mut languages = (snapshot.languages.len() as u32).to_le_bytes().to_vec();
        for language in &snapshot.languages {
            put_str(&mut languages, language);
        }
        put_section(&mut result, 9, &languages);

        let mut zone = Vec::new();
        put_str(&mut zone, ""); // Windows zone keys are not IANA names.
        zone.extend_from_slice(&snapshot.zone.from.to_le_bytes());
        zone.extend_from_slice(&snapshot.zone.until.to_le_bytes());
        zone.extend_from_slice(&(snapshot.zone.offsets.len() as u32).to_le_bytes());
        for (at, minutes) in &snapshot.zone.offsets {
            zone.extend_from_slice(&at.to_le_bytes());
            zone.extend_from_slice(&minutes.to_le_bytes());
        }
        put_section(&mut result, 10, &zone);

        put_section(
            &mut result,
            11,
            &storage_pairs(&self.session_keys, |key| lookup(true, key)),
        );
        put_section(&mut result, 12, &env_pairs(&self.env_vars, env_lookup));
        result
    }

    pub(crate) fn environment(
        &self,
        snapshot: &Snapshot,
        media: &MediaSnapshot,
        lookup: impl FnMut(bool, &str) -> Option<String>,
        env_lookup: impl FnMut(&str) -> Option<String>,
    ) -> Vec<u8> {
        let mut result = self.environment_core(snapshot, media, None, lookup, env_lookup);
        // Runtime environment snapshots carry no launch-file handles (count=0, refused=0).
        put_section(&mut result, 16, &[0; 8]);
        result
    }

    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) fn boot(
        &self,
        snapshot: &Snapshot,
        media: &MediaSnapshot,
        lookup: impl FnMut(bool, &str) -> Option<String>,
        env_lookup: impl FnMut(&str) -> Option<String>,
    ) -> Result<Vec<u8>> {
        self.boot_with_launch(snapshot, media, None, &[0; 8], lookup, env_lookup)
    }

    pub(crate) fn boot_with_launch(
        &self,
        snapshot: &Snapshot,
        media: &MediaSnapshot,
        launch_url: Option<&str>,
        launch_files_body: &[u8],
        lookup: impl FnMut(bool, &str) -> Option<String>,
        env_lookup: impl FnMut(&str) -> Option<String>,
    ) -> Result<Vec<u8>> {
        let mut result = self.environment_core(snapshot, media, launch_url, lookup, env_lookup);
        let mut startup = Reader::new(&self.startup);
        match startup.u8()? {
            0 => {
                let mut root = vec![0];
                put_str(&mut root, "");
                put_str(&mut root, "div");
                put_section(&mut result, 13, &root);
                put_section(&mut result, 14, &[0]);
            }
            1 => {
                let start = startup.bytes;
                startup.name()?;
                put_section(&mut result, 13, &start[..start.len() - startup.bytes.len()]);
                put_section(&mut result, 14, &[1, 0, 0xff, 0xff, 0xff, 0xff]);
            }
            profile => return Err(format!("unknown startup profile {profile}")),
        }
        // Section 16 follows sections 13 and 14 so tag numbers remain strictly ascending.
        put_section(&mut result, 16, launch_files_body);
        Ok(result)
    }
}

fn put_section(bytes: &mut Vec<u8>, tag: u8, body: &[u8]) {
    bytes.push(tag);
    bytes.extend_from_slice(&(body.len() as u32).to_le_bytes());
    bytes.extend_from_slice(body);
}

fn read_strings(reader: &mut Reader<'_>) -> Result<Vec<String>> {
    (0..reader.u32()?).map(|_| reader.str()).collect()
}

fn read_env_vars(reader: &mut Reader<'_>) -> Result<Vec<String>> {
    let count = reader.u32()? as usize;
    if count > MAX_ENV_VARS {
        return Err(format!(
            "declared environment variables ({count}) exceed {MAX_ENV_VARS}"
        ));
    }
    let mut vars = Vec::with_capacity(count);
    let mut seen = BTreeSet::new();
    for _ in 0..count {
        let name = reader.str()?;
        if name.is_empty() || name.len() > MAX_ENV_KEY_BYTES {
            return Err(format!(
                "declared environment variable {name:?} must be 1 to {MAX_ENV_KEY_BYTES} UTF-8 bytes"
            ));
        }
        if name.contains('\0') || name.contains('=') {
            return Err(format!(
                "declared environment variable {name:?} must not contain '=' or NUL"
            ));
        }
        let upper = name.to_ascii_uppercase();
        if upper.starts_with("ROC_WINDOWS_SPEC") {
            return Err(format!(
                "declared environment variable {name:?} uses reserved ROC_WINDOWS_SPEC prefix"
            ));
        }
        if !seen.insert(upper) {
            return Err(format!(
                "declared environment variable {name:?} is duplicated"
            ));
        }
        vars.push(name);
    }
    Ok(vars)
}

fn storage_pairs(keys: &[String], mut get: impl FnMut(&str) -> Option<String>) -> Vec<u8> {
    let mut bytes = vec![1, 0, 0, 0, 0];
    let mut count = 0_u32;
    for key in keys {
        if let Some(value) = get(key) {
            put_str(&mut bytes, key);
            put_str(&mut bytes, &value);
            count += 1;
        }
    }
    bytes[1..5].copy_from_slice(&count.to_le_bytes());
    bytes
}

fn env_pairs(keys: &[String], mut get: impl FnMut(&str) -> Option<String>) -> Vec<u8> {
    let mut bytes = vec![0, 0, 0, 0];
    let mut count = 0_u32;
    for key in keys {
        if let Some(value) = get(key) {
            put_str(&mut bytes, key);
            put_str(&mut bytes, &value);
            count += 1;
        }
    }
    bytes[0..4].copy_from_slice(&count.to_le_bytes());
    bytes
}

pub(crate) type Key = usize;
pub(crate) const ROOT: Key = 0;

/// The element tag and listeners the host bridges follow. The tree keeps
/// an index of the nodes that carry them, so bridges never scan.
pub(crate) const ASSET_IMAGE_TAG: &str = "ui-asset-image";
pub(crate) const RASTER_BIND_EVENT: &str = "roc-raster-bind";
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) const SYSTEM_FACTS_EVENT: &str = "roc-system-facts";
/// A `prim-layer` listens for this to learn its buffer binding (service
/// kind 121, `buffer_bridge`).
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) const BUFFER_BIND_EVENT: &str = "roc-buffer-bind";
/// Policy bit on opcode 11 (`LISTEN`) marking a document-level key listener
/// (`Engine.on_document_key` in `roc-signals`).
pub(crate) const DOCUMENT_KEY_POLICY: u32 = 16;
/// Listener payload kind for keyboard events (`Engine.on_key` / `Engine.on_document_key`).
pub(crate) const KEY_LISTENER_KIND: u8 = 4;
const INDEXED_TAGS: [&str; 1] = [ASSET_IMAGE_TAG];
pub(crate) const VIDEO_BIND_EVENT: &str = "roc-video-bind";
const INDEXED_EVENTS: [&str; 4] = [
    RASTER_BIND_EVENT,
    SYSTEM_FACTS_EVENT,
    BUFFER_BIND_EVENT,
    VIDEO_BIND_EVENT,
];

#[derive(Clone)]
pub(crate) enum Kind {
    Element(String),
    Text,
    Comment,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Listener {
    pub(crate) handler: u32,
    pub(crate) kind: u8,
    pub(crate) policies: u32,
}

/// No slot: the end of a sibling chain or of the free list.
const NIL: u32 = u32::MAX;
/// The key a free slot holds.
const FREE: Key = Key::MAX;

#[derive(Clone, Copy)]
struct Slot {
    key: Key,
    prev: u32,
    next: u32,
}

/// A node's children in order: a doubly linked list threaded through a
/// slab the parent owns, so inserting before a sibling, removing and
/// moving are O(1) and walking stays inside one allocation (wire-3,
/// reconcile-12). Each child records its slot (`Node::slot`), so the tree
/// finds a child without a scan. Removed slots are reused, so the slab is
/// as large as the most children the node has held at once. Indexing is
/// O(index); `as_slice` builds a flat copy once per change for callers
/// that need a slice.
#[derive(Clone)]
pub(crate) struct Children {
    slots: Vec<Slot>,
    head: u32,
    tail: u32,
    free: u32,
    len: usize,
    flat: std::cell::OnceCell<Box<[Key]>>,
}

impl Default for Children {
    fn default() -> Self {
        Self {
            slots: Vec::new(),
            head: NIL,
            tail: NIL,
            free: NIL,
            len: 0,
            flat: std::cell::OnceCell::new(),
        }
    }
}

impl Children {
    #[cfg(test)]
    pub(crate) fn len(&self) -> usize {
        self.len
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.len == 0
    }

    pub(crate) fn iter(&self) -> ChildIter<'_> {
        ChildIter {
            slots: &self.slots,
            front: self.head,
            back: self.tail,
            left: self.len,
        }
    }

    #[cfg(test)]
    pub(crate) fn first(&self) -> Option<&Key> {
        self.iter().next()
    }

    #[cfg(test)]
    pub(crate) fn last(&self) -> Option<&Key> {
        self.iter().next_back()
    }

    /// The child at `index`, walking from the nearer end.
    pub(crate) fn get(&self, index: usize) -> Option<&Key> {
        if index >= self.len {
            None
        } else if index <= self.len / 2 {
            self.iter().nth(index)
        } else {
            self.iter().nth_back(self.len - 1 - index)
        }
    }

    /// The children as a slice, built once after each change.
    #[cfg(test)]
    pub(crate) fn as_slice(&self) -> &[Key] {
        self.flat.get_or_init(|| self.iter().copied().collect())
    }

    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn to_vec(&self) -> Vec<Key> {
        self.iter().copied().collect()
    }

    /// Whether slot `at` holds `key`.
    fn holds(&self, at: u32, key: Key) -> bool {
        key != FREE
            && self
                .slots
                .get(at as usize)
                .is_some_and(|slot| slot.key == key)
    }

    /// The child after the one in slot `at`.
    fn next_after(&self, at: u32) -> Option<Key> {
        let next = self.slots[at as usize].next;
        (next != NIL).then(|| self.slots[next as usize].key)
    }

    /// The child before the one in slot `at`.
    #[cfg(test)]
    fn prev_before(&self, at: u32) -> Option<Key> {
        let prev = self.slots[at as usize].prev;
        (prev != NIL).then(|| self.slots[prev as usize].key)
    }

    /// Link `key` in before the child in slot `before`, or last, and
    /// return its slot.
    fn link(&mut self, key: Key, before: Option<u32>) -> u32 {
        self.flat.take();
        let (prev, next) = match before {
            Some(at) => (self.slots[at as usize].prev, at),
            None => (self.tail, NIL),
        };
        let slot = Slot { key, prev, next };
        let at = if self.free != NIL {
            let at = self.free;
            self.free = self.slots[at as usize].next;
            self.slots[at as usize] = slot;
            at
        } else {
            self.slots.push(slot);
            u32::try_from(self.slots.len() - 1).expect("fewer than 2^32 children")
        };
        match prev {
            NIL => self.head = at,
            prev => self.slots[prev as usize].next = at,
        }
        match next {
            NIL => self.tail = at,
            next => self.slots[next as usize].prev = at,
        }
        self.len += 1;
        at
    }

    /// Unlink the child in slot `at`, a live slot, and free the slot.
    fn unlink(&mut self, at: u32) {
        self.flat.take();
        let Slot { prev, next, .. } = self.slots[at as usize];
        match prev {
            NIL => self.head = next,
            prev => self.slots[prev as usize].next = next,
        }
        match next {
            NIL => self.tail = prev,
            next => self.slots[next as usize].prev = prev,
        }
        self.slots[at as usize] = Slot {
            key: FREE,
            prev: NIL,
            next: self.free,
        };
        self.free = at;
        self.len -= 1;
    }

    /// Check the links: the chain from `head` visits `len` live slots
    /// with matching back links and ends at `tail`, the free list holds
    /// every other slot, and the flat copy, if built, matches.
    #[cfg(test)]
    fn check(&self) -> std::result::Result<(), String> {
        let mut seen = vec![false; self.slots.len()];
        let (mut at, mut prev, mut count) = (self.head, NIL, 0);
        while at != NIL {
            let slot = self
                .slots
                .get(at as usize)
                .ok_or(format!("child link to missing slot {at}"))?;
            if std::mem::replace(&mut seen[at as usize], true) {
                return Err(format!("child slot {at} is linked twice"));
            }
            if slot.key == FREE || slot.prev != prev {
                return Err(format!("child slot {at} has a bad back link or is free"));
            }
            (prev, at, count) = (at, slot.next, count + 1);
        }
        if prev != self.tail || count != self.len {
            return Err(format!(
                "child chain ends at {prev} after {count} slots; tail {} len {}",
                self.tail, self.len
            ));
        }
        let mut at = self.free;
        while at != NIL {
            let slot = self
                .slots
                .get(at as usize)
                .ok_or(format!("free link to missing slot {at}"))?;
            if std::mem::replace(&mut seen[at as usize], true) || slot.key != FREE {
                return Err(format!("free slot {at} is linked twice or live"));
            }
            at = slot.next;
        }
        if seen.contains(&false) {
            return Err("a child slot is neither linked nor free".into());
        }
        if let Some(flat) = self.flat.get()
            && !flat.iter().eq(self.iter())
        {
            return Err("the flat child list is stale".into());
        }
        Ok(())
    }
}

/// The children in order, from either end.
#[derive(Clone)]
pub(crate) struct ChildIter<'a> {
    slots: &'a [Slot],
    front: u32,
    back: u32,
    left: usize,
}

impl<'a> Iterator for ChildIter<'a> {
    type Item = &'a Key;

    fn next(&mut self) -> Option<&'a Key> {
        if self.left == 0 {
            return None;
        }
        let slot = &self.slots[self.front as usize];
        self.front = slot.next;
        self.left -= 1;
        Some(&slot.key)
    }

    fn size_hint(&self) -> (usize, Option<usize>) {
        (self.left, Some(self.left))
    }
}

impl DoubleEndedIterator for ChildIter<'_> {
    fn next_back(&mut self) -> Option<Self::Item> {
        if self.left == 0 {
            return None;
        }
        let slot = &self.slots[self.back as usize];
        self.back = slot.prev;
        self.left -= 1;
        Some(&slot.key)
    }
}

impl ExactSizeIterator for ChildIter<'_> {}

impl<'a> IntoIterator for &'a Children {
    type Item = &'a Key;
    type IntoIter = ChildIter<'a>;

    fn into_iter(self) -> ChildIter<'a> {
        self.iter()
    }
}

impl std::fmt::Debug for Children {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_list().entries(self.iter()).finish()
    }
}

impl PartialEq<[Key]> for Children {
    fn eq(&self, other: &[Key]) -> bool {
        self.iter().eq(other)
    }
}

impl<const N: usize> PartialEq<[Key; N]> for Children {
    fn eq(&self, other: &[Key; N]) -> bool {
        self.iter().eq(other)
    }
}

#[derive(Clone)]
pub(crate) struct Node {
    pub(crate) kind: Kind,
    pub(crate) text: String,
    pub(crate) children: Children,
    pub(crate) attrs: BTreeMap<String, String>,
    listeners: BTreeMap<String, Listener>,
    parent: Option<Key>,
    /// This node's slot in its parent's `children`.
    slot: u32,
    id: Option<u32>,
    holes: Vec<(Key, HoleKind)>,
    /// The ref ids that point here, so forgetting the node drops exactly
    /// its refs instead of sweeping every ref (wire-4).
    refs: Vec<u32>,
    /// The tree revision of this node's creation or last value change.
    revision: u64,
    /// The newest revision of any change at or below this node: a value
    /// change, a created node or a changed child list.
    subtree_revision: u64,
    /// Guard set when the engine removes this node from `Tree`.
    removed_token: Option<RemovedToken>,
}

impl Node {
    fn new(kind: Kind, text: String) -> Self {
        Self {
            kind,
            text,
            children: Children::default(),
            attrs: BTreeMap::new(),
            listeners: BTreeMap::new(),
            parent: None,
            slot: NIL,
            id: None,
            holes: Vec::new(),
            refs: Vec::new(),
            revision: 0,
            subtree_revision: 0,
            removed_token: None,
        }
    }

    pub(crate) fn listens(&self, name: &str) -> bool {
        self.listeners.contains_key(name)
    }

    pub(crate) fn attr(&self, name: &str) -> Option<&str> {
        self.attrs.get(name).map(String::as_str)
    }

    /// The tree revision at which this node was created or its text,
    /// attributes or listeners last changed value.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn revision(&self) -> u64 {
        self.revision
    }

    /// The newest tree revision of any change in this node's subtree, so a
    /// collection can skip its rows while it is no newer than the revision
    /// it last synced at.
    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) fn subtree_revision(&self) -> u64 {
        self.subtree_revision
    }

    /// Set or remove an attribute, and say whether its value changed.
    fn set_attr(&mut self, name: String, value: Option<String>) -> bool {
        match value {
            Some(value) => match self.attrs.get_mut(&name) {
                Some(old) if *old == value => false,
                Some(old) => {
                    *old = value;
                    true
                }
                None => {
                    self.attrs.insert(name, value);
                    true
                }
            },
            None => self.attrs.remove(&name).is_some(),
        }
    }

    fn set_text(&mut self, text: String) -> bool {
        let changed = self.text != text;
        if changed {
            self.text = text;
        }
        changed
    }
}

/// What view commands changed since the last `Tree::take_changes`. Every
/// key here is live. `Surface::sync_changed` syncs exactly these.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Changes {
    /// Nodes created, or whose text, attributes or listeners changed value.
    /// Setting a value to what it already is records nothing (wire-2).
    pub(crate) changed: BTreeSet<Key>,
    /// Nodes whose list of children changed.
    pub(crate) structure: BTreeSet<Key>,
    /// Nodes moved among their siblings. Nothing else changes place: a
    /// move keeps its parent, and every other child list change creates
    /// or removes nodes.
    pub(crate) moved: BTreeSet<Key>,
    /// Nodes removed since the last `Tree::take_changes`.
    pub(crate) removed: Vec<Key>,
}

#[derive(Clone)]
enum HoleKind {
    Text,
    Attr(String),
    Event(String, Listener),
    Id,
    Ref,
    Prop(String),
}

#[derive(Clone)]
struct Hole {
    kind: HoleKind,
    path: Vec<usize>,
}

#[derive(Clone)]
struct TemplateNode {
    node: Node,
    children: Vec<Self>,
}

#[derive(Clone)]
struct Template {
    root: TemplateNode,
    holes: Vec<Hole>,
}

impl Template {
    fn decode(bytes: &[u8]) -> Result<Self> {
        fn node(reader: &mut Reader<'_>, depth: usize) -> Result<TemplateNode> {
            if depth > MAX_DEPTH {
                return Err("template nesting is too deep".into());
            }
            let (node, children) = match reader.u8()? {
                1 => {
                    let mut element = Node::new(Kind::Element(reader.name()?), String::new());
                    reader.u8()?; // Child container.
                    for _ in 0..reader.u8()? {
                        element.attrs.insert(reader.name()?, reader.str()?);
                    }
                    let children = (0..reader.u8()?)
                        .map(|_| node(reader, depth + 1))
                        .collect::<Result<_>>()?;
                    (element, children)
                }
                2 => (Node::new(Kind::Text, reader.str()?), Vec::new()),
                3 => (Node::new(Kind::Comment, reader.str()?), Vec::new()),
                kind => return Err(format!("unknown template node {kind}")),
            };
            Ok(TemplateNode { node, children })
        }

        let mut reader = Reader::new(bytes);
        let root = node(&mut reader, 0)?;
        let mut holes = Vec::new();
        for _ in 0..reader.u8()? {
            let tag = reader.u8()?;
            let path = (0..reader.u8()?)
                .map(|_| {
                    reader.u8()?;
                    Ok(reader.u8()? as usize)
                })
                .collect::<Result<_>>()?;
            let kind = match tag {
                1 => HoleKind::Text,
                2 => HoleKind::Attr(reader.name()?),
                3 => {
                    let handler = u32::from(reader.u8()?);
                    let event = reader.str()?;
                    let kind = reader.u8()?;
                    let policies = reader.u32()?;
                    HoleKind::Event(
                        event,
                        Listener {
                            handler,
                            kind,
                            policies,
                        },
                    )
                }
                4 => HoleKind::Id,
                5 => HoleKind::Ref,
                6 => HoleKind::Prop(property(reader.u8()?)?),
                other => return Err(format!("unknown hole type {other}")),
            };
            holes.push(Hole { kind, path });
        }
        if !reader.done() {
            return Err("unread template data".into());
        }
        Ok(Self { root, holes })
    }
}

fn property(id: u8) -> Result<String> {
    match id {
        1 => Ok("value".into()),
        2 => Ok("checked".into()),
        3 => Ok("pointer-zone".into()),
        4 => Ok("keymap-down".into()),
        5 => Ok("keymap-up".into()),
        _ => Err(format!("unsupported property {id}")),
    }
}

pub(crate) struct Tree {
    nodes: BTreeMap<Key, Node>,
    ids: BTreeMap<u32, Key>,
    refs: BTreeMap<u32, Key>,
    templates: BTreeMap<u32, Template>,
    next: Key,
    /// Bumped by every command that changes a node's value or a child list.
    revision: u64,
    /// The revision of the last child-list change anywhere.
    structure_revision: u64,
    /// The revision of the last node removal anywhere.
    removed_revision: u64,
    changes: Changes,
    tagged: BTreeMap<&'static str, BTreeSet<Key>>,
    listening: BTreeMap<&'static str, BTreeSet<Key>>,
    /// Active document-level key registrations (`Engine.on_document_key`), in
    /// mount order so reverse iteration finds the most recently mounted match.
    document_keys: Vec<(Key, String)>,
    /// Listeners detached via `UNLISTEN` (opcode `38`) since the last drain.
    removed_listeners: Vec<RemovedListener>,
    removed_counter: Option<Arc<RemovedCounter>>,
}

impl Tree {
    pub(crate) fn new() -> Self {
        let mut root = Node::new(Kind::Element(String::new()), String::new());
        root.id = Some(0);
        Self {
            nodes: BTreeMap::from([(ROOT, root)]),
            ids: BTreeMap::from([(0, ROOT)]),
            refs: BTreeMap::new(),
            templates: BTreeMap::new(),
            next: 1,
            revision: 0,
            structure_revision: 0,
            removed_revision: 0,
            changes: Changes::default(),
            tagged: BTreeMap::new(),
            listening: BTreeMap::new(),
            document_keys: Vec::new(),
            removed_listeners: Vec::new(),
            // Isolate unit-test trees from the process-wide `NODES_*_TOTAL`
            // atomics so parallel tests never race with `observe::tests`.
            removed_counter: {
                #[cfg(test)]
                {
                    Some(Arc::new(RemovedCounter::default()))
                }
                #[cfg(not(test))]
                {
                    None
                }
            },
        }
    }

    #[cfg(test)]
    pub(crate) fn with_global_removed_counter() -> Self {
        let mut tree = Self::new();
        tree.removed_counter = None;
        tree
    }

    #[cfg(test)]
    fn with_removed_counter(removed_counter: Arc<RemovedCounter>) -> Self {
        let mut tree = Self::new();
        tree.removed_counter = Some(removed_counter);
        tree
    }

    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn take_removed_listeners(&mut self) -> Vec<RemovedListener> {
        std::mem::take(&mut self.removed_listeners)
    }

    #[cfg(windows)]
    pub(crate) fn nodes(&self) -> impl Iterator<Item = (Key, &Node)> {
        self.nodes.iter().map(|(&key, node)| (key, node))
    }

    /// Copy just the nodes needed for a read-only scene projection. Keep the
    /// original keys so the projection can bind the mounted scene's resources.
    #[cfg(windows)]
    pub(crate) fn snapshot_subtree(&self, root: Key) -> Self {
        let mut snapshot = Self::new();
        let mut stack = vec![root];
        while let Some(key) = stack.pop() {
            let mut node = self.node(key).clone();
            stack.extend(node.children.iter().copied());
            if key == root {
                node.parent = None;
            }
            snapshot.nodes.insert(key, node);
        }
        snapshot
    }

    pub(crate) fn node(&self, key: Key) -> &Node {
        &self.nodes[&key]
    }

    #[cfg(any(windows, test))]
    pub(crate) fn parent(&self, key: Key) -> Option<Key> {
        self.nodes.get(&key)?.parent
    }

    pub(crate) fn contains(&self, key: Key) -> bool {
        self.nodes.contains_key(&key)
    }

    /// The sibling after `key`, O(1).
    #[cfg(all(windows, test))]
    pub(crate) fn next_sibling(&self, key: Key) -> Option<Key> {
        let node = self.nodes.get(&key)?;
        self.node(node.parent?).children.next_after(node.slot)
    }

    /// The sibling before `key`, O(1).
    #[cfg(all(windows, test))]
    pub(crate) fn prev_sibling(&self, key: Key) -> Option<Key> {
        let node = self.nodes.get(&key)?;
        self.node(node.parent?).children.prev_before(node.slot)
    }

    /// Resolve a Protocol 28 reference target id (`opcode 18`): either an
    /// explicit template ref-hole binding (`self.refs`) or a direct element
    /// wire id (`self.ids`, emitted by `roc-signals` for direct `CreateElement`
    /// refs and by `TeaRuntime`).
    pub(crate) fn reference(&self, id: u32) -> Option<Key> {
        self.refs.get(&id).or_else(|| self.ids.get(&id)).copied()
    }

    /// Bumped by every command that changed something.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn revision(&self) -> u64 {
        self.revision
    }

    /// The revision of the last change to any node's children. While it
    /// stays the same no node was created, removed or moved.
    pub(crate) fn structure_revision(&self) -> u64 {
        self.structure_revision
    }

    /// The revision of the last node removal anywhere. While it stays the
    /// same, every previously live `Key` is still in the tree.
    pub(crate) fn removed_revision(&self) -> u64 {
        self.removed_revision
    }

    /// Whether any child list changed since `structure_revision` returned
    /// `revision`: a node was created, removed or moved, a list was
    /// cleared, or an element's text replaced its children.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn structure_changed_since(&self, revision: u64) -> bool {
        self.structure_revision != revision
    }

    /// What changed since the last `take_changes`.
    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) fn changes(&self) -> &Changes {
        &self.changes
    }

    pub(crate) fn take_changes(&mut self) -> Changes {
        std::mem::take(&mut self.changes)
    }

    /// The live elements with an indexed tag (`ASSET_IMAGE_TAG`), in key
    /// order.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn tagged(&self, tag: &str) -> impl Iterator<Item = Key> + '_ {
        self.tagged.get(tag).into_iter().flatten().copied()
    }

    /// The live nodes with a listener for an indexed event
    /// (`RASTER_BIND_EVENT`, `SYSTEM_FACTS_EVENT`, `BUFFER_BIND_EVENT`, `VIDEO_BIND_EVENT`), in
    /// key order.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn listening(&self, event: &str) -> impl Iterator<Item = Key> + '_ {
        self.listening.get(event).into_iter().flatten().copied()
    }

    /// Whether any document-level key listeners are currently registered.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn has_document_keys(&self) -> bool {
        !self.document_keys.is_empty()
    }

    /// Active document-level key registrations for `event` (`"keydown"` or
    /// `"keyup"`), ordered most-recently-mounted first.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub(crate) fn document_key_listeners<'a>(
        &'a self,
        event: &'a str,
    ) -> impl Iterator<Item = (Key, u32, Listener)> + 'a {
        self.document_keys
            .iter()
            .rev()
            .filter_map(move |(key, ev)| {
                if ev != event {
                    return None;
                }
                let (node, listener) = self.mounted_event(*key, event)?;
                (listener.kind == KEY_LISTENER_KIND
                    && (listener.policies & DOCUMENT_KEY_POLICY) != 0)
                    .then_some((*key, node, listener))
            })
    }

    pub(crate) fn event(&self, mut key: Key, name: &str) -> Option<(u32, Listener)> {
        loop {
            let node = self.nodes.get(&key)?;
            if let Some(&listener) = node.listeners.get(name) {
                let route = std::iter::successors(Some(key), |&key| self.node(key).parent)
                    .find_map(|key| self.node(key).id)?;
                return Some((route, listener));
            }
            key = node.parent?;
        }
    }

    pub(crate) fn mounted_event(&self, key: Key, name: &str) -> Option<(u32, Listener)> {
        let node = self.nodes.get(&key)?;
        let listener = *node.listeners.get(name)?;
        let route = std::iter::successors(Some(key), |&key| self.node(key).parent)
            .find_map(|key| self.node(key).id)?;
        Some((route, listener))
    }

    pub(crate) fn caption(&self, key: Key) -> String {
        let node = self.node(key);
        let mut text = node.text.clone();
        for &child in &node.children {
            if matches!(self.node(child).kind, Kind::Text) {
                text.push_str(&self.node(child).text);
            }
        }
        text
    }

    /// The node a wire id names, for tests that build trees by id.
    #[cfg(test)]
    pub(crate) fn key(&self, id: u32) -> Option<Key> {
        self.ids.get(&id).copied()
    }

    fn get(&self, id: u32) -> Result<Key> {
        self.ids
            .get(&id)
            .copied()
            .ok_or_else(|| format!("unknown node {id}"))
    }

    fn node_mut(&mut self, key: Key) -> &mut Node {
        self.nodes.get_mut(&key).unwrap()
    }

    fn bump(&mut self) -> u64 {
        self.revision += 1;
        self.revision
    }

    /// Record that `key` was created or its value changed.
    fn touch(&mut self, key: Key) {
        let revision = self.bump();
        self.node_mut(key).revision = revision;
        self.changes.changed.insert(key);
        self.stamp_ancestors(key, revision);
    }

    /// Record that `parent`'s children changed.
    fn restructure(&mut self, parent: Key) {
        self.structure_revision = self.bump();
        self.changes.structure.insert(parent);
        self.stamp_ancestors(parent, self.structure_revision);
    }

    /// Stamp `key` and its ancestors with `revision`, O(depth).
    fn stamp_ancestors(&mut self, key: Key, revision: u64) {
        let mut at = Some(key);
        while let Some(key) = at {
            let node = self.node_mut(key);
            node.subtree_revision = revision;
            at = node.parent;
        }
    }

    fn allocate(&mut self, node: Node) -> Key {
        let key = self.next;
        self.next += 1;
        if let Kind::Element(tag) = &node.kind
            && let Some(tag) = INDEXED_TAGS
                .into_iter()
                .find(|indexed| *indexed == tag.as_str())
        {
            self.tagged.entry(tag).or_default().insert(key);
        }
        self.nodes.insert(key, node);
        key
    }

    fn register(&mut self, key: Key, id: u32) -> Result<()> {
        if self.ids.contains_key(&id) {
            return Err(format!("duplicate node {id}"));
        }
        if self.node(key).id.is_some() {
            // Two id holes on one template node would orphan the first id.
            return Err("a node has one wire id".into());
        }
        self.node_mut(key).id = Some(id);
        self.ids.insert(id, key);
        Ok(())
    }

    /// Point ref `id` at `key`, returning its previous target.
    fn point(&mut self, id: u32, key: Key) -> Option<Key> {
        let old = self.refs.insert(id, key);
        if old != Some(key) {
            if let Some(old) = old
                && let Some(node) = self.nodes.get_mut(&old)
            {
                node.refs.retain(|&other| other != id);
            }
            self.node_mut(key).refs.push(id);
        }
        old
    }

    /// Add or replace a listener, and say whether it changed.
    fn listen(&mut self, key: Key, name: String, listener: Listener) -> bool {
        if let Some(event) = INDEXED_EVENTS.into_iter().find(|event| *event == name) {
            self.listening.entry(event).or_default().insert(key);
        }
        let is_doc_key =
            listener.kind == KEY_LISTENER_KIND && (listener.policies & DOCUMENT_KEY_POLICY) != 0;
        if is_doc_key {
            if !self
                .document_keys
                .iter()
                .any(|(existing, event)| *existing == key && event == &name)
            {
                self.document_keys.push((key, name.clone()));
            }
        } else if !self.document_keys.is_empty() {
            self.document_keys
                .retain(|(existing, event)| !(*existing == key && event == &name));
        }
        self.node_mut(key).listeners.insert(name, listener) != Some(listener)
    }

    /// Release all out-of-tree document key registrations owned by `key`.
    fn release_document_keys(&mut self, key: Key) {
        self.document_keys.retain(|(existing, _)| *existing != key);
    }

    /// Detach a single listener by `name` from `key` (`UNLISTEN`, opcode 38).
    fn unlisten(&mut self, key: Key, name: &str) -> Option<Listener> {
        let listener = self.node_mut(key).listeners.remove(name)?;
        if let Some(keys) = self.listening.get_mut(name) {
            keys.remove(&key);
        }
        if !self.document_keys.is_empty() {
            self.document_keys
                .retain(|(existing, event)| !(*existing == key && event == name));
        }
        let id = self.node(key).id;
        let route =
            std::iter::successors(Some(key), |&k| self.nodes.get(&k).and_then(|n| n.parent))
                .find_map(|k| self.nodes.get(&k).and_then(|n| n.id));
        self.removed_listeners.push(RemovedListener {
            key,
            id,
            route,
            name: name.to_owned(),
            listener,
        });
        Some(listener)
    }

    /// Fail unless `parent` may take a child: it is not `key` or inside
    /// it, and it is not nested too deeply.
    fn admit(&self, parent: Key, key: Option<Key>) -> Result<()> {
        let mut ancestor = Some(parent);
        for depth in 0.. {
            let Some(at) = ancestor else { break };
            if depth > MAX_DEPTH || Some(at) == key {
                return Err("cyclic or too deeply nested node tree".into());
            }
            ancestor = self.node(at).parent;
        }
        Ok(())
    }

    /// Resolve and check where a new node goes, before anything changes:
    /// before `before_id` in its parent, or last in `parent_id`.
    fn placement(&self, parent_id: u32, before_id: u32) -> Result<(Key, Option<Key>)> {
        let parent = self.get(parent_id)?;
        let before = (before_id != 0).then(|| self.get(before_id)).transpose()?;
        let parent = before
            .and_then(|key| self.node(key).parent)
            .unwrap_or(parent);
        if before.is_some_and(|before| self.node(before).parent != Some(parent)) {
            return Err("anchor is outside parent".into());
        }
        self.admit(parent, None)?;
        Ok((parent, before))
    }

    /// The slot of `child` in `parent`'s children: one lookup, counted as
    /// one `tree-scan` step.
    fn slot_in(&self, parent: Key, child: Key) -> Option<u32> {
        crate::work::add(crate::work::Op::TreeScan, 1);
        let node = self.nodes.get(&child)?;
        (node.parent == Some(parent) && self.node(parent).children.holds(node.slot, child))
            .then_some(node.slot)
    }

    /// Insert a detached `key` into `parent` before `before`, a child of
    /// `parent`, in O(1).
    fn adopt(&mut self, key: Key, parent: Key, before: Option<Key>) -> Result<()> {
        let anchor = match before {
            Some(before) => Some(
                self.slot_in(parent, before)
                    .ok_or("anchor is outside parent")?,
            ),
            None => None,
        };
        let slot = self.node_mut(parent).children.link(key, anchor);
        let node = self.node_mut(key);
        node.parent = Some(parent);
        node.slot = slot;
        Ok(())
    }

    /// Take `key` out of its parent in O(1), returning the parent.
    fn detach(&mut self, key: Key) -> Result<Key> {
        let parent = self.node(key).parent.ok_or("cannot detach root node")?;
        let slot = self
            .slot_in(parent, key)
            .ok_or("node is missing from its parent")?;
        self.node_mut(parent).children.unlink(slot);
        let node = self.node_mut(key);
        node.parent = None;
        node.slot = NIL;
        Ok(parent)
    }

    /// Drop a detached subtree with its ids, refs and index entries.
    fn forget(&mut self, key: Key) {
        self.forget_subtree(key, true);
    }

    fn forget_subtree(&mut self, key: Key, record: bool) {
        let mut pending = vec![key];
        while let Some(key) = pending.pop() {
            let mut node = self.nodes.remove(&key).expect("forgotten nodes are live");
            node.removed_token = Some(RemovedToken::new(self.removed_counter.as_ref()));
            if let Some(id) = node.id {
                self.ids.remove(&id);
            }
            crate::work::add(crate::work::Op::TreeScan, node.refs.len() as u64);
            for id in node.refs {
                if self.refs.get(&id) == Some(&key) {
                    self.refs.remove(&id);
                }
            }
            if let Kind::Element(tag) = &node.kind
                && let Some(keys) = self.tagged.get_mut(tag.as_str())
            {
                keys.remove(&key);
            }
            for name in node.listeners.keys() {
                if let Some(keys) = self.listening.get_mut(name.as_str()) {
                    keys.remove(&key);
                }
            }
            if !self.document_keys.is_empty() {
                self.release_document_keys(key);
            }
            self.changes.changed.remove(&key);
            self.changes.structure.remove(&key);
            self.changes.moved.remove(&key);
            if record {
                self.changes.removed.push(key);
            }
            pending.extend(&node.children);
        }
        if record {
            self.removed_revision = self.bump();
        }
    }

    fn clear(&mut self, parent: Key) {
        let children = std::mem::take(&mut self.node_mut(parent).children);
        if children.is_empty() {
            return;
        }
        for &child in &children {
            self.forget(child);
        }
        self.restructure(parent);
    }

    fn clone_row(
        &mut self,
        template: &TemplateNode,
        parent: Option<Key>,
        created: &mut Vec<Key>,
    ) -> Key {
        let mut node = template.node.clone();
        node.parent = parent;
        let key = self.allocate(node);
        created.push(key);
        for child in &template.children {
            let child = self.clone_row(child, Some(key), created);
            let slot = self.node_mut(key).children.link(child, None);
            self.node_mut(child).slot = slot;
        }
        key
    }

    fn instantiate(&mut self, reader: &mut Reader<'_>) -> Result<()> {
        let id = reader.u32()?;
        let parent = reader.u32()?;
        let before = reader.u32()?;
        let template_id = reader.u32()?;
        let (parent, before) = self.placement(parent, before)?;
        // Borrow the template out of the map instead of cloning it (wire-7).
        let template = self
            .templates
            .remove(&template_id)
            .ok_or_else(|| format!("unknown template {template_id}"))?;
        let mut created = Vec::new();
        let row = self.clone_row(&template.root, None, &mut created);
        let mut displaced = Vec::new();
        let filled = self.fill(row, id, &template, reader, &mut displaced);
        self.templates.insert(template_id, template);
        if let Err(error) = filled {
            // Leave the tree as it was: no half-built row, no stray ids or refs.
            self.forget_subtree(row, false);
            for (ref_id, old) in displaced.into_iter().rev() {
                match old {
                    Some(old) if self.nodes.contains_key(&old) => {
                        self.point(ref_id, old);
                    }
                    _ => {}
                }
            }
            return Err(error);
        }
        self.adopt(row, parent, before)?;
        let revision = self.bump();
        for key in created {
            let node = self.node_mut(key);
            node.revision = revision;
            node.subtree_revision = revision;
            self.changes.changed.insert(key);
        }
        self.restructure(parent);
        Ok(())
    }

    fn fill(
        &mut self,
        row: Key,
        id: u32,
        template: &Template,
        reader: &mut Reader<'_>,
        displaced: &mut Vec<(u32, Option<Key>)>,
    ) -> Result<()> {
        self.register(row, id)?;
        for hole in &template.holes {
            let mut key = row;
            for &index in &hole.path {
                key = *self
                    .node(key)
                    .children
                    .get(index)
                    .ok_or("invalid template hole path")?;
            }
            match &hole.kind {
                HoleKind::Text => self.node_mut(key).text = reader.str()?,
                HoleKind::Attr(name) => {
                    let value = reader.presence()?;
                    self.node_mut(key).set_attr(name.clone(), value);
                }
                HoleKind::Event(name, listener) => {
                    self.listen(key, name.clone(), *listener);
                }
                HoleKind::Id => self.register(key, reader.u32()?)?,
                HoleKind::Ref => {
                    let ref_id = reader.u32()?;
                    displaced.push((ref_id, self.point(ref_id, key)));
                }
                HoleKind::Prop(name) => {
                    let value = reader.str()?;
                    self.node_mut(key).set_attr(name.clone(), Some(value));
                }
            }
            self.node_mut(row).holes.push((key, hole.kind.clone()));
        }
        Ok(())
    }

    /// Apply view commands, leaving host effects to the caller. A command
    /// that fails leaves the tree as it was.
    pub(crate) fn command(&mut self, opcode: u8, reader: &mut Reader<'_>) -> Result<bool> {
        match opcode {
            1 => self.instantiate(reader)?,
            2 | 3 | 22 => {
                let row = self.get(reader.u32()?)?;
                let index = reader.u8()? as usize;
                let (key, kind) = self
                    .node(row)
                    .holes
                    .get(index)
                    .ok_or("unknown row hole")?
                    .clone();
                if !self.nodes.contains_key(&key) {
                    return Err("row hole node was removed".into());
                }
                let changed = match (opcode, kind) {
                    (2, HoleKind::Text) => {
                        let text = reader.str()?;
                        self.node_mut(key).set_text(text)
                    }
                    (3, HoleKind::Attr(name)) => {
                        let value = reader.presence()?;
                        self.node_mut(key).set_attr(name, value)
                    }
                    (22, HoleKind::Prop(name)) => {
                        let value = reader.str()?;
                        self.node_mut(key).set_attr(name, Some(value))
                    }
                    _ => return Err("command does not match row hole".into()),
                };
                if changed {
                    self.touch(key);
                }
            }
            4 => {
                let key = self.get(reader.u32()?)?;
                let before_id = reader.u32()?;
                let before = (before_id != 0).then(|| self.get(before_id)).transpose()?;
                if before != Some(key) {
                    let parent = self.node(key).parent.ok_or("cannot detach root node")?;
                    if before.is_some_and(|before| self.node(before).parent != Some(parent)) {
                        return Err("anchor is outside parent".into());
                    }
                    self.admit(parent, Some(key))?;
                    let slot = self
                        .slot_in(parent, key)
                        .ok_or("node is missing from its parent")?;
                    // Moving a node before its own next sibling changes nothing.
                    if self.node(parent).children.next_after(slot) != before {
                        self.detach(key)?;
                        self.adopt(key, parent, before)?;
                        self.restructure(parent);
                        self.changes.moved.insert(key);
                    }
                }
            }
            5 => {
                let key = self.get(reader.u32()?)?;
                let parent = self.detach(key)?;
                self.forget(key);
                self.restructure(parent);
            }
            6 => {
                let parent = self.get(reader.u32()?)?;
                reader.u32()?; // Site id.
                self.clear(parent);
            }
            7 => {
                let id = reader.u32()?;
                let len = reader.u32()? as usize;
                self.templates
                    .insert(id, Template::decode(reader.raw(len)?)?);
            }
            8 | 10 | 26 => {
                let id = reader.u32()?;
                let parent = reader.u32()?;
                let before = reader.u32()?;
                let node = match opcode {
                    8 => {
                        let name = reader.name()?;
                        reader.u8()?; // Child container.
                        Node::new(Kind::Element(name), String::new())
                    }
                    10 => Node::new(Kind::Text, reader.str()?),
                    _ => Node::new(Kind::Comment, reader.str()?),
                };
                if self.ids.contains_key(&id) {
                    return Err(format!("duplicate node {id}"));
                }
                let (parent, before) = self.placement(parent, before)?;
                let key = self.allocate(node);
                self.register(key, id)?;
                self.adopt(key, parent, before)?;
                self.touch(key);
                self.restructure(parent);
            }
            9 => {
                let key = self.get(reader.u32()?)?;
                let name = reader.name()?;
                let value = reader.presence()?;
                if self.node_mut(key).set_attr(name, value) {
                    self.touch(key);
                }
            }
            11 => {
                let key = self.get(reader.u32()?)?;
                let handler = reader.u32()?;
                let name = reader.str()?;
                let kind = reader.u8()?;
                let policies = reader.u32()?;
                let listener = Listener {
                    handler,
                    kind,
                    policies,
                };
                if self.listen(key, name, listener) {
                    self.touch(key);
                }
            }
            12 => {
                let key = self.get(reader.u32()?)?;
                let text = reader.str()?;
                if matches!(self.node(key).kind, Kind::Element(_)) {
                    self.clear(key);
                }
                if self.node_mut(key).set_text(text) {
                    self.touch(key);
                }
            }
            21 => {
                let key = self.get(reader.u32()?)?;
                let name = property(reader.u8()?)?;
                let value = reader.str()?;
                if self.node_mut(key).set_attr(name, Some(value)) {
                    self.touch(key);
                }
            }
            23 => {
                let id = reader.u32()?;
                if let Some(&key) = self.ids.get(&id) {
                    self.release_document_keys(key);
                }
            }
            38 => {
                let key = self.get(reader.u32()?)?;
                let name = reader.str()?;
                if self.unlisten(key, &name).is_some() {
                    self.touch(key);
                }
            }
            _ => return Ok(false),
        }
        Ok(true)
    }
}

/// A tree as nested values keyed by wire id and position, never by
/// `Key`, so trees built by different command sequences compare equal
/// when they hold the same nodes. Templates and row hole metadata are left
/// out.
#[cfg(test)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Canonical {
    pub(crate) root: CanonicalNode,
    /// Each live ref and the child-index path from the root to its target.
    pub(crate) refs: BTreeMap<u32, Vec<usize>>,
}

#[cfg(test)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct CanonicalNode {
    pub(crate) id: Option<u32>,
    /// `element:<tag>`, `text` or `comment`.
    pub(crate) kind: String,
    pub(crate) text: String,
    pub(crate) attrs: BTreeMap<String, String>,
    pub(crate) listeners: BTreeMap<String, Listener>,
    pub(crate) children: Vec<CanonicalNode>,
}

#[cfg(test)]
impl Kind {
    pub(crate) fn canonical(&self) -> String {
        match self {
            Kind::Element(tag) => format!("element:{tag}"),
            Kind::Text => "text".into(),
            Kind::Comment => "comment".into(),
        }
    }
}

#[cfg(test)]
impl Tree {
    pub(crate) fn canonical(&self) -> Canonical {
        fn walk(tree: &Tree, key: Key) -> CanonicalNode {
            let node = tree.node(key);
            CanonicalNode {
                id: node.id,
                kind: node.kind.canonical(),
                text: node.text.clone(),
                attrs: node.attrs.clone(),
                listeners: node.listeners.clone(),
                children: node
                    .children
                    .iter()
                    .map(|&child| walk(tree, child))
                    .collect(),
            }
        }
        Canonical {
            root: walk(self, ROOT),
            refs: self
                .refs
                .iter()
                .map(|(&id, &key)| (id, self.path(key)))
                .collect(),
        }
    }

    /// The child-index path from the root to a live node.
    pub(crate) fn path(&self, mut key: Key) -> Vec<usize> {
        let mut path = Vec::new();
        while let Some(parent) = self.node(key).parent {
            let index = self
                .node(parent)
                .children
                .iter()
                .position(|&child| child == key);
            path.push(index.expect("parent lists its child"));
            key = parent;
        }
        path.reverse();
        path
    }

    /// Check every structural invariant the commands maintain, naming the
    /// first one broken:
    ///
    /// - the root is live, has wire id 0 and no parent;
    /// - each child's parent points back, and each parent lists each of its
    ///   children exactly once;
    /// - each child list's links are consistent (`Children::check`), and
    ///   each child's slot holds it in its parent's list;
    /// - every node is reachable from the root exactly once (no cycles, no
    ///   shared children, no orphaned keys), and every key is below `next`;
    /// - `ids` and the nodes carrying ids are a bijection;
    /// - every ref targets a live node, which lists the ref, and every ref a
    ///   node lists points to it;
    /// - every row hole names either a removed node or a node inside its row;
    /// - the tag and listener indices hold exactly the live nodes that
    ///   carry an indexed tag or listener;
    /// - recorded changes name only live nodes, no revision is ahead of the
    ///   tree's, and each subtree revision covers the node and its children.
    pub(crate) fn check_invariants(&self) -> std::result::Result<(), String> {
        let root = self.nodes.get(&ROOT).ok_or("the root node is missing")?;
        if root.parent.is_some() || root.id != Some(0) || self.ids.get(&0) != Some(&ROOT) {
            return Err("the root must be wire id 0 with no parent".into());
        }
        for (&key, node) in &self.nodes {
            if key >= self.next {
                return Err(format!("key {key} is not below next {}", self.next));
            }
            for &child in &node.children {
                let Some(child_node) = self.nodes.get(&child) else {
                    return Err(format!("{key} lists removed child {child}"));
                };
                if child_node.parent != Some(key) {
                    return Err(format!(
                        "child {child} of {key} names parent {:?}",
                        child_node.parent
                    ));
                }
            }
            if let Some(parent) = node.parent {
                let listed = self
                    .nodes
                    .get(&parent)
                    .ok_or(format!("{key} names removed parent {parent}"))?
                    .children
                    .iter()
                    .filter(|&&child| child == key)
                    .count();
                if listed != 1 {
                    return Err(format!("parent {parent} lists {key} {listed} times"));
                }
            } else if key != ROOT {
                return Err(format!("{key} is orphaned: it has no parent"));
            }
            node.children
                .check()
                .map_err(|error| format!("children of {key}: {error}"))?;
            if let Some(parent) = node.parent
                && !self.nodes[&parent].children.holds(node.slot, key)
            {
                return Err(format!("{key}'s slot {} in {parent} is stale", node.slot));
            }
            if node.revision > self.revision || node.subtree_revision > self.revision {
                return Err(format!("{key} is at a future revision"));
            }
            if node.subtree_revision < node.revision {
                return Err(format!("{key}'s subtree revision is older than its own"));
            }
            if let Some(child) = node
                .children
                .iter()
                .find(|child| self.nodes[child].subtree_revision > node.subtree_revision)
            {
                return Err(format!(
                    "{key}'s subtree revision is older than child {child}'s"
                ));
            }
        }

        let mut seen = BTreeSet::new();
        let mut pending = vec![ROOT];
        while let Some(key) = pending.pop() {
            if !seen.insert(key) {
                return Err(format!("{key} is reachable twice: a cycle or shared child"));
            }
            pending.extend(&self.nodes[&key].children);
        }
        if seen.len() != self.nodes.len() {
            let orphans: Vec<_> = self
                .nodes
                .keys()
                .filter(|key| !seen.contains(key))
                .collect();
            return Err(format!("unreachable keys {orphans:?}"));
        }

        for (&id, &key) in &self.ids {
            if self.nodes.get(&key).and_then(|node| node.id) != Some(id) {
                return Err(format!("id {id} names {key}, which does not carry it"));
            }
        }
        let carried = self.nodes.values().filter(|node| node.id.is_some()).count();
        if carried != self.ids.len() {
            return Err(format!(
                "{carried} nodes carry ids but {} are registered",
                self.ids.len()
            ));
        }

        for (&id, &key) in &self.refs {
            let node = self
                .nodes
                .get(&key)
                .ok_or(format!("ref {id} targets removed node {key}"))?;
            if node.refs.iter().filter(|&&other| other == id).count() != 1 {
                return Err(format!("ref {id} is not listed once on its target {key}"));
            }
        }
        for (&key, node) in &self.nodes {
            for id in &node.refs {
                if self.refs.get(id) != Some(&key) {
                    return Err(format!("{key} lists ref {id}, which points elsewhere"));
                }
            }
        }

        for (&row, node) in &self.nodes {
            for &(hole, _) in &node.holes {
                if !self.nodes.contains_key(&hole) {
                    continue;
                }
                let inside = std::iter::successors(Some(hole), |&key| self.nodes[&key].parent)
                    .any(|key| key == row);
                if !inside {
                    return Err(format!("row {row} has a hole at {hole}, outside the row"));
                }
            }
        }

        let carrying = |carries: &dyn Fn(&Node) -> bool| -> BTreeSet<Key> {
            self.nodes
                .iter()
                .filter(|(_, node)| carries(node))
                .map(|(&key, _)| key)
                .collect()
        };
        for tag in INDEXED_TAGS {
            let keys = carrying(&|node| matches!(&node.kind, Kind::Element(own) if own == tag));
            if self.tagged(tag).collect::<BTreeSet<_>>() != keys {
                return Err(format!("the {tag} index is stale"));
            }
        }
        for event in INDEXED_EVENTS {
            let keys = carrying(&|node| node.listens(event));
            if self.listening(event).collect::<BTreeSet<_>>() != keys {
                return Err(format!("the {event} listener index is stale"));
            }
        }
        let mut seen_document_keys = BTreeSet::new();
        for (key, event) in &self.document_keys {
            if !seen_document_keys.insert((*key, event.as_str())) {
                return Err(format!(
                    "duplicate document key registration ({key}, {event})"
                ));
            }
            let Some(node) = self.nodes.get(key) else {
                return Err(format!(
                    "document key registration targets removed node {key}"
                ));
            };
            let Some(listener) = node.listeners.get(event) else {
                return Err(format!(
                    "document key registration ({key}, {event}) has no matching listener"
                ));
            };
            if listener.kind != KEY_LISTENER_KIND || (listener.policies & DOCUMENT_KEY_POLICY) == 0
            {
                return Err(format!(
                    "document key registration ({key}, {event}) is not a document key listener"
                ));
            }
        }

        let recorded = self
            .changes
            .changed
            .iter()
            .chain(&self.changes.structure)
            .chain(&self.changes.moved);
        if let Some(key) = recorded
            .into_iter()
            .find(|key| !self.nodes.contains_key(key))
        {
            return Err(format!("changes name removed node {key}"));
        }
        if self.structure_revision > self.revision {
            return Err("the structure revision is ahead of the tree".into());
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ints(out: &mut Vec<u8>, words: &[u32]) {
        for word in words {
            out.extend_from_slice(&word.to_le_bytes());
        }
    }

    fn name(out: &mut Vec<u8>, text: &str) {
        out.push(0);
        put_str(out, "");
        put_str(out, text);
    }

    fn apply(tree: &mut Tree, bytes: &[u8]) {
        let mut reader = Reader::new(bytes);
        while !reader.done() {
            let opcode = reader.u8().unwrap();
            assert!(tree.command(opcode, &mut reader).unwrap());
        }
    }

    #[test]
    fn keeps_input_properties_and_policies_on_elements_and_template_holes() {
        let mut bytes = vec![8];
        ints(&mut bytes, &[1, 0, 0]);
        name(&mut bytes, "ui-asset-image");
        bytes.push(0);
        bytes.push(21);
        ints(&mut bytes, &[1]);
        bytes.push(3);
        put_str(&mut bytes, "source");
        bytes.push(11);
        ints(&mut bytes, &[1, 4]);
        put_str(&mut bytes, "pointerdown");
        bytes.push(3);
        ints(&mut bytes, &[4]);

        let mut template = vec![1];
        name(&mut template, "ui-asset-image");
        template.extend_from_slice(&[0, 0, 0, 2]);
        template.extend_from_slice(&[6, 0, 3]); // Top-level pointer zone property.
        template.extend_from_slice(&[3, 0, 8]); // Top-level pointer listener.
        put_str(&mut template, "pointermove");
        template.push(3);
        ints(&mut template, &[8]); // Latest move.
        bytes.push(7);
        ints(&mut bytes, &[9, template.len() as u32]);
        bytes.extend(template);
        bytes.push(1);
        ints(&mut bytes, &[2, 0, 0, 9]);
        put_str(&mut bytes, "clone");

        let mut tree = Tree::new();
        apply(&mut tree, &bytes);
        let element = tree.get(1).unwrap();
        let clone = tree.get(2).unwrap();
        assert!(tree.node(element).listens("pointerdown"));
        assert_eq!(tree.node(element).attr("pointer-zone"), Some("source"));
        assert_eq!(
            tree.mounted_event(element, "pointerdown")
                .unwrap()
                .1
                .policies,
            4
        );
        assert!(tree.node(clone).listens("pointermove"));
        assert_eq!(tree.node(clone).attr("pointer-zone"), Some("clone"));
        assert_eq!(
            tree.mounted_event(clone, "pointermove").unwrap().1.policies,
            8
        );
    }

    #[test]
    fn cloned_rows_keep_identity_and_route_their_handlers() {
        let mut template = vec![1];
        name(&mut template, "ui-button");
        template.extend_from_slice(&[0, 1]);
        name(&mut template, "enabled");
        put_str(&mut template, "true");
        template.extend_from_slice(&[1, 2]);
        put_str(&mut template, "");
        template.extend_from_slice(&[3, 1, 1, 0, 0, 3, 0, 2]);
        put_str(&mut template, "click");
        template.push(10);
        ints(&mut template, &[0]);
        template.extend_from_slice(&[5, 0]); // Reference to the row root.

        let mut bytes = vec![7];
        ints(&mut bytes, &[100, template.len() as u32]);
        bytes.extend(template);
        for (id, caption) in [(20, "first"), (21, "second")] {
            bytes.push(1);
            ints(&mut bytes, &[id, 0, 0, 100]);
            put_str(&mut bytes, caption);
            ints(&mut bytes, &[id + 100]);
        }
        bytes.push(4);
        ints(&mut bytes, &[21, 20]);
        let mut tree = Tree::new();
        apply(&mut tree, &bytes);

        let first = tree.get(20).unwrap();
        let second = tree.get(21).unwrap();
        assert_eq!(tree.node(ROOT).children, [second, first]);
        assert!(matches!(&tree.node(first).kind, Kind::Element(tag) if tag == "ui-button"));
        assert_eq!(tree.caption(second), "second");
        assert_eq!(tree.node(second).attr("enabled"), Some("true"));
        assert_eq!(tree.reference(121), Some(second));
        assert_eq!(tree.reference(20), Some(first));
        assert_eq!(
            tree.event(second, "click"),
            Some((
                21,
                Listener {
                    handler: 2,
                    kind: 10,
                    policies: 0
                }
            ))
        );

        let mut update = vec![2];
        ints(&mut update, &[21]);
        update.push(0);
        put_str(&mut update, "updated");
        update.push(5);
        ints(&mut update, &[20]);
        apply(&mut tree, &update);
        assert_eq!(tree.caption(second), "updated");
        assert_eq!(tree.node(ROOT).children, [second]);
        assert!(!tree.contains(first));
    }

    #[test]
    fn child_lists_link_reuse_slots_and_index_from_either_end() {
        let mut children = Children::default();
        let a = children.link(10, None);
        let c = children.link(30, None);
        let b = children.link(20, Some(c));
        children.link(5, Some(a));
        assert_eq!(children, [5, 10, 20, 30]);
        assert_eq!(children.as_slice(), [5, 10, 20, 30]);
        children.check().unwrap();
        children.unlink(b);
        assert_eq!(children.next_after(a), Some(30));
        assert!(!children.holds(b, 20));
        // The freed slot is reused, and the flat copy follows the change.
        assert_eq!(children.link(25, None), b);
        assert_eq!(children.as_slice(), [5, 10, 30, 25]);
        assert_eq!(
            children.iter().rev().copied().collect::<Vec<_>>(),
            [25, 30, 10, 5]
        );
        assert_eq!(
            (0..5).map(|i| children.get(i).copied()).collect::<Vec<_>>(),
            [Some(5), Some(10), Some(30), Some(25), None]
        );
        assert_eq!((children.first(), children.last()), (Some(&5), Some(&25)));
        children.check().unwrap();
        for at in [a, c, b] {
            children.unlink(at);
        }
        assert_eq!(children, [5]);
        children.check().unwrap();
    }

    #[test]
    fn malformed_wire_data_is_an_error() {
        let mut reader = Reader::new(&[255, 255, 255, 255, 0]);
        assert_eq!(reader.str().unwrap_err(), "truncated wire data");
        let mut reader = Reader::new(&[1, 0, 0, 0, 255]);
        assert_eq!(reader.str().unwrap_err(), "invalid UTF-8 in wire data");
    }

    #[test]
    fn boot_read_copies_declared_storage_and_frames_sections() {
        let source = Declarations {
            local_keys: vec!["key".into()],
            media_queries: vec![
                "(min-width: 1008px)".into(),
                "(prefers-color-scheme: dark)".into(),
                "(max-width: 639px)".into(),
            ],
            env_vars: vec!["APP_FLAG".into(), "APP_EMPTY".into(), "APP_UNSET".into()],
            startup: vec![0],
            ..Declarations::default()
        };
        let media = MediaSnapshot {
            width_dip: 1280.0,
            height_dip: 800.0,
            dark: true,
            reduced_motion: false,
            forced_colors: false,
        };
        let bytes = source
            .boot(
                &Snapshot::simulated(123, 3),
                &media,
                |session, key| {
                    assert!(!session);
                    assert_eq!(key, "key");
                    Some("value".into())
                },
                |key| match key {
                    "APP_FLAG" => Some("1".into()),
                    "APP_EMPTY" => Some(String::new()),
                    "APP_UNSET" => None,
                    other => panic!("unexpected env lookup: {other}"),
                },
            )
            .unwrap();
        let mut frame = Reader::new(&bytes);
        let mut tags = Vec::new();
        while !frame.done() {
            let tag = frame.u8().unwrap();
            tags.push(tag);
            let len = frame.u32().unwrap() as usize;
            let section = frame.raw(len).unwrap();
            if tag == 2 {
                let mut values = Reader::new(section);
                assert_eq!(values.u8().unwrap(), 1);
                assert_eq!(values.u32().unwrap(), 1);
                assert_eq!(values.str().unwrap(), "key");
                assert_eq!(values.str().unwrap(), "value");
            }
            if tag == 6 {
                assert_eq!(section, &[1, 1, 0]);
            }
            if tag == 12 {
                let mut values = Reader::new(section);
                assert_eq!(values.u32().unwrap(), 2);
                assert_eq!(values.str().unwrap(), "APP_FLAG");
                assert_eq!(values.str().unwrap(), "1");
                assert_eq!(values.str().unwrap(), "APP_EMPTY");
                assert_eq!(values.str().unwrap(), "");
                assert!(values.done());
            }
        }
        assert_eq!(tags, [1, 2, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 16]);

        let build_declarations = |env_names: &[&str]| {
            let mut env_body = (env_names.len() as u32).to_le_bytes().to_vec();
            for name in env_names {
                put_str(&mut env_body, name);
            }
            let mut keys = Vec::new();
            for (tag, body) in [
                (2_u8, vec![0; 4]),
                (6, vec![0; 4]),
                (10, vec![3, 0]),
                (11, vec![0; 4]),
                (12, env_body),
                (14, vec![0]),
            ] {
                keys.push(tag);
                ints(&mut keys, &[body.len() as u32]);
                keys.extend(body);
            }
            keys
        };
        let keys = build_declarations(&["APP_FLAG", "MY_FEATURE_FLAG"]);
        let decoded = Declarations::decode(&keys).unwrap();
        assert_eq!(decoded.zone_days, 3);
        assert_eq!(decoded.env_vars, ["APP_FLAG", "MY_FEATURE_FLAG"]);
        assert_eq!(decoded.worker_budget_mib, 0);

        let with_section_15 = |body: &[u8]| {
            let mut bytes = keys.clone();
            bytes.push(15);
            ints(&mut bytes, &[body.len() as u32]);
            bytes.extend_from_slice(body);
            bytes
        };
        assert_eq!(
            Declarations::decode(&with_section_15(&0_u32.to_le_bytes()))
                .unwrap()
                .worker_budget_mib,
            0
        );
        assert_eq!(
            Declarations::decode(&with_section_15(&512_u32.to_le_bytes()))
                .unwrap()
                .worker_budget_mib,
            512
        );
        assert_eq!(
            Declarations::decode(&with_section_15(&MAX_WORKER_BUDGET_MIB.to_le_bytes()))
                .unwrap()
                .worker_budget_mib,
            MAX_WORKER_BUDGET_MIB
        );
        assert!(
            Declarations::decode(&with_section_15(&(MAX_WORKER_BUDGET_MIB + 1).to_le_bytes()))
                .is_err()
        );
        assert!(Declarations::decode(&with_section_15(&[1, 2])).is_err());
        assert!(Declarations::decode(&with_section_15(&[0, 0, 0, 0, 0])).is_err());

        // Section 12 validation enforces bounds, forbidden characters, reserved prefix, and uniqueness.
        let max_names: Vec<String> = (0..MAX_ENV_VARS).map(|i| format!("APP_VAR_{i}")).collect();
        let max_refs: Vec<&str> = max_names.iter().map(String::as_str).collect();
        assert_eq!(
            Declarations::decode(&build_declarations(&max_refs))
                .unwrap()
                .env_vars
                .len(),
            MAX_ENV_VARS
        );
        let mut over_refs = max_refs;
        over_refs.push("APP_OVER");
        assert!(Declarations::decode(&build_declarations(&over_refs)).is_err());
        assert!(Declarations::decode(&build_declarations(&[""])).is_err());
        let ok_len = "A".repeat(MAX_ENV_KEY_BYTES);
        let too_long = "A".repeat(MAX_ENV_KEY_BYTES + 1);
        assert!(Declarations::decode(&build_declarations(&[&ok_len])).is_ok());
        assert!(Declarations::decode(&build_declarations(&[&too_long])).is_err());
        assert!(Declarations::decode(&build_declarations(&["A=B"])).is_err());
        assert!(Declarations::decode(&build_declarations(&["=C:"])).is_err());
        assert!(Declarations::decode(&build_declarations(&["A\0B"])).is_err());
        assert!(Declarations::decode(&build_declarations(&["ROC_WINDOWS_SPEC"])).is_err());
        assert!(Declarations::decode(&build_declarations(&["roc_windows_spec_verify"])).is_err());
        assert!(Declarations::decode(&build_declarations(&["APP_FLAG", "app_flag"])).is_err());
    }

    // A firing that could not read the wall clock once reused the empty
    // Timeout tag, which the Roc clock reader rejects as a contract error.
    #[test]
    fn clock_failures_have_their_own_answer_and_keep_intervals_running() {
        assert_eq!(clock_unavailable(false), service_answer(true, 84, 0, &[]));
        assert_eq!(clock_unavailable(true), service_answer(false, 84, 0, &[]));
        assert_eq!(timer_tick(-1, true), service_answer(false, 5, 0, &[255; 8]));
    }

    #[test]
    fn enabled_flag_accepts_empty_true_and_one() {
        assert!(enabled_flag(""));
        assert!(enabled_flag("true"));
        assert!(enabled_flag("1"));
        assert!(!enabled_flag("false"));
        assert!(!enabled_flag("0"));
    }

    #[test]
    fn removed_revision_ignores_inserts_and_tracks_removed_keys() {
        use crate::wire_builder::Commands;
        let mut tree = Tree::new();
        Commands::new()
            .element(1, 0, 0, "ui-vstack")
            .element(2, 1, 0, "ui-text")
            .element(3, 1, 0, "ui-text")
            .apply(&mut tree)
            .unwrap();
        let k2 = tree.key(2).unwrap();
        let rev0 = tree.removed_revision();
        assert_eq!(rev0, 0);
        assert!(tree.take_changes().removed.is_empty());

        // Reordering does not advance removed_revision.
        Commands::new().move_before(3, 2).apply(&mut tree).unwrap();
        assert_eq!(tree.removed_revision(), rev0);
        assert!(tree.take_changes().removed.is_empty());

        // Removing node 2 advances removed_revision and records k2.
        Commands::new().remove(2).apply(&mut tree).unwrap();
        assert!(tree.removed_revision() > rev0);
        assert_eq!(tree.take_changes().removed, vec![k2]);
    }

    #[test]
    fn tracks_document_key_listeners_in_mount_order_and_releases_on_opcode_23_or_removal() {
        use crate::wire_builder::Commands;
        let mut tree = Tree::new();
        assert!(!tree.has_document_keys());

        Commands::new()
            .element(1, 0, 0, "prim-box")
            .element(2, 1, 0, "prim-box")
            .element(3, 1, 0, "prim-box")
            .element(4, 1, 0, "prim-box")
            // Node 1: document keydown (handler 10, DOCUMENT = 16)
            .prop(1, 4, "pa----P1:k")
            .listen_with(1, 10, "keydown", KEY_LISTENER_KIND, DOCUMENT_KEY_POLICY)
            // Node 2: non-document element keydown (policies = 0) — must not enter document_keys.
            .prop(2, 4, "pa-----5:Enter")
            .listen_with(2, 20, "keydown", KEY_LISTENER_KIND, 0)
            // Node 3: document keydown with STOP + DOCUMENT (18) and document keyup (16).
            .prop(3, 4, "pa-----6:Escape")
            .listen_with(3, 30, "keydown", KEY_LISTENER_KIND, DOCUMENT_KEY_POLICY | 2)
            .prop(3, 5, "ka-----2:F5")
            .listen_with(3, 31, "keyup", KEY_LISTENER_KIND, DOCUMENT_KEY_POLICY)
            // Node 4: document keydown mounted last (handler 40).
            .prop(4, 4, "pa----P1:s")
            .listen_with(4, 40, "keydown", KEY_LISTENER_KIND, DOCUMENT_KEY_POLICY)
            .apply(&mut tree)
            .unwrap();
        tree.check_invariants().unwrap();
        assert!(tree.has_document_keys());

        // Most-recently-mounted order: 4 -> 3 -> 1 (node 2 is element-level only).
        let down: Vec<(u32, u32)> = tree
            .document_key_listeners("keydown")
            .map(|(_, node, l)| (node, l.handler))
            .collect();
        assert_eq!(down, vec![(4, 40), (3, 30), (1, 10)]);
        let up: Vec<(u32, u32)> = tree
            .document_key_listeners("keyup")
            .map(|(_, node, l)| (node, l.handler))
            .collect();
        assert_eq!(up, vec![(3, 31)]);

        // Opcode 23 releases node 3's document registrations (both keydown & keyup).
        let mut release = vec![23];
        ints(&mut release, &[3]);
        apply(&mut tree, &release);
        tree.check_invariants().unwrap();
        let down: Vec<(u32, u32)> = tree
            .document_key_listeners("keydown")
            .map(|(_, node, l)| (node, l.handler))
            .collect();
        assert_eq!(down, vec![(4, 40), (1, 10)]);
        assert_eq!(tree.document_key_listeners("keyup").count(), 0);

        // Opcode 23 for an unknown/already-gone wire id is a benign no-op.
        let mut release_unknown = vec![23];
        ints(&mut release_unknown, &[999]);
        apply(&mut tree, &release_unknown);
        tree.check_invariants().unwrap();

        // Replacing a document listener with a non-document one drops its registration.
        Commands::new()
            .listen_with(4, 41, "keydown", KEY_LISTENER_KIND, 0)
            .apply(&mut tree)
            .unwrap();
        tree.check_invariants().unwrap();
        let down: Vec<(u32, u32)> = tree
            .document_key_listeners("keydown")
            .map(|(_, node, l)| (node, l.handler))
            .collect();
        assert_eq!(down, vec![(1, 10)]);

        // Removing node 1 via opcode 5 cleans up its registration even without opcode 23.
        Commands::new().remove(1).apply(&mut tree).unwrap();
        tree.check_invariants().unwrap();
        assert!(!tree.has_document_keys());
    }

    #[test]
    fn unlisten_removes_listener_and_document_key_without_removing_node() {
        use crate::wire_builder::Commands;
        let mut tree = Tree::new();
        Commands::new()
            .element(1, 0, 0, "prim-box")
            .element(2, 1, 0, "prim-box")
            .listen(2, 10, "click")
            .listen(2, 11, "hover-change")
            .listen_with(2, 12, "keydown", KEY_LISTENER_KIND, DOCUMENT_KEY_POLICY)
            .apply(&mut tree)
            .unwrap();
        let key2 = tree.key(2).unwrap();
        assert!(tree.node(key2).listens("click"));
        assert!(tree.node(key2).listens("hover-change"));
        assert!(tree.node(key2).listens("keydown"));
        assert!(tree.has_document_keys());

        // Protocol 28 UNLISTEN (opcode 38): 38u8 || node:u32 || type:str
        let mut cmd = vec![38u8];
        ints(&mut cmd, &[2]);
        put_str(&mut cmd, "click");
        cmd.push(38u8);
        ints(&mut cmd, &[2]);
        put_str(&mut cmd, "keydown");
        apply(&mut tree, &cmd);
        tree.check_invariants().unwrap();

        // Node remains live; unlisted listeners and document key registration are gone.
        assert_eq!(tree.key(2), Some(key2));
        assert!(!tree.node(key2).listens("click"));
        assert!(!tree.node(key2).listens("keydown"));
        assert!(tree.node(key2).listens("hover-change"));
        assert!(!tree.has_document_keys());

        let removed = tree.take_removed_listeners();
        assert_eq!(removed.len(), 2);
        assert_eq!(removed[0].name, "click");
        assert_eq!(removed[0].listener.handler, 10);
        assert_eq!(removed[0].id, Some(2));
        assert_eq!(removed[1].name, "keydown");
        assert_eq!(removed[1].listener.handler, 12);

        // Unlistening a missing listener on a live node is a benign no-op.
        let mut missing_listener = vec![38u8];
        ints(&mut missing_listener, &[2]);
        put_str(&mut missing_listener, "nonexistent");
        apply(&mut tree, &missing_listener);
        assert!(tree.take_removed_listeners().is_empty());

        // Unknown node id in UNLISTEN fails cleanly without altering removed_listeners.
        let mut bad = Vec::new();
        ints(&mut bad, &[999]);
        put_str(&mut bad, "click");
        let mut bad_reader = Reader::new(&bad);
        assert!(tree.command(38, &mut bad_reader).is_err());
        assert!(tree.take_removed_listeners().is_empty());
    }

    #[test]
    fn removed_nodes_counts_drop_to_zero_when_freed() {
        use crate::wire_builder::Commands;
        let counter = Arc::new(RemovedCounter::default());
        let mut tree = Tree::with_removed_counter(Arc::clone(&counter));
        Commands::new()
            .element(1, 0, 0, "prim-box")
            .element(2, 1, 0, "prim-box")
            .element(3, 2, 0, "prim-box")
            .apply(&mut tree)
            .unwrap();
        Commands::new().remove(2).apply(&mut tree).unwrap();
        assert_eq!(counter.removed.load(Ordering::Relaxed), 2);
        assert_eq!(counter.kept.load(Ordering::Relaxed), 0);

        // Retaining a RemovedToken keeps `kept == 1` until dropped.
        let held = RemovedToken::new(Some(&counter));
        let clone = held.clone();
        assert_eq!(counter.kept.load(Ordering::Relaxed), 2);
        drop(held);
        assert_eq!(counter.kept.load(Ordering::Relaxed), 1);
        drop(clone);
        assert_eq!(counter.kept.load(Ordering::Relaxed), 0);
    }
}
