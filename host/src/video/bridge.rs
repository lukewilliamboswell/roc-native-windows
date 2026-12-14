//! One binding per mounted video view. Only the binding id crosses the
//! scene tree. A file arrives in the command's checked handle list.
use super::*;
use crate::Event;
use crate::scene::SceneWireEvent;
use crate::wire::{Key, Node, Reader, Tree, VIDEO_BIND_EVENT};
use host_policy::grants::Feature;
use std::cell::RefCell;
use std::collections::BTreeMap;
use std::rc::Rc;
use std::time::{Duration, Instant};

#[derive(Default)]
pub(crate) struct Bridge {
    pub(crate) views: BTreeMap<Key, Rc<RefCell<View>>>,
}

impl Controls {
    fn read(node: &Node) -> Self {
        let number = |key, min, max| {
            node.attr(key)
                .and_then(|n| n.parse::<f64>().ok())
                .filter(|n| n.is_finite())
                .unwrap_or(1.0)
                .clamp(min, max)
        };
        let seek = node
            .attr("video-seek")
            .and_then(|s| {
                let (seq, value) = s.split_once(',')?;
                let seq = seq.parse().ok()?;
                Some(match value {
                    "+" => Seek::Step(seq, true),
                    "-" => Seek::Step(seq, false),
                    _ => Seek::Position(seq, value.parse().ok()?),
                })
            })
            .unwrap_or(Seek::None);
        Self {
            playing: node.attr("video-play") == Some("true"),
            muted: node.attr("video-muted") == Some("true"),
            rate: number("video-rate", 0.25, 4.0),
            volume: number("video-volume", 0.0, 1.0),
            fit: match node.attr("video-fit") {
                Some("cover") => Fit::Cover,
                Some("fill") => Fit::Fill,
                _ => Fit::Contain,
            },
            seek,
        }
    }
}

pub(crate) struct View {
    controls: Controls,
    simulated: bool,
    driver: Option<Box<dyn Driver>>,
    status: Status,
    sent: Option<Status>,
    dirty: bool,
    next: Instant,
    pub(crate) placeholder: bool,
}

impl View {
    fn new(controls: Controls) -> Self {
        Self {
            controls,
            simulated: false,
            driver: None,
            status: Status::new("idle"),
            sent: None,
            dirty: true,
            next: Instant::now(),
            placeholder: false,
        }
    }

    fn load(&mut self, source: Source, simulated: bool) {
        let clear = self.simulated;
        *self = Self::new(self.controls);
        self.placeholder = clear;
        if matches!(source, Source::Empty) {
            return;
        }
        let Some(open) = OPEN
            .get()
            .filter(|_| crate::grants::sealed().is_some_and(|g| g.has(Feature::Video)))
        else {
            self.status = Status::new("denied");
            return;
        };
        let file = match source {
            Source::Asset(name) => FileSlice::asset(&name),
            Source::File(input) => {
                if !crate::grants::sealed().is_some_and(|g| g.has(Feature::Files)) {
                    self.status = Status::new("denied");
                    return;
                }
                input
            }
            Source::Empty => None,
        };
        let Some(file) = file else {
            self.status = Status::new("unreadable");
            return;
        };
        if simulated {
            self.simulated = true;
            self.status = Status {
                state: "ready",
                position: 0,
                duration: 10_000,
                width: 1280,
                height: 720,
            };
            self.simulate(true, 0);
        } else {
            match open(file) {
                Ok(driver) => {
                    self.driver = Some(driver);
                    self.status = Status::new("loading");
                }
                Err(_) => self.status = Status::new("unavailable"),
            }
        }
    }

    fn simulate(&mut self, seek: bool, elapsed_ms: u64) {
        if !self.simulated {
            return;
        }
        let before = self.status;
        let status = &mut self.status;
        if seek {
            status.position = match self.controls.seek {
                Seek::None => status.position,
                Seek::Position(_, position) => position,
                Seek::Step(_, true) if !self.controls.playing => status.position.saturating_add(33),
                Seek::Step(_, false) if !self.controls.playing => {
                    status.position.saturating_sub(33)
                }
                Seek::Step(..) => status.position,
            };
        }
        if self.controls.playing {
            let delta = (self.controls.rate * elapsed_ms as f64).round() as u64;
            status.position = status.position.saturating_add(delta);
        }
        status.position = status.position.min(status.duration);
        status.state = if status.position == status.duration {
            "ended"
        } else if self.controls.playing {
            "playing"
        } else {
            "paused"
        };
        // Time that passes over a paused clip changes nothing, so it leaves
        // nothing for a tick to report.
        if seek || self.status != before {
            self.placeholder = true;
            self.dirty = true;
        }
    }

    pub(crate) fn layer(&mut self, bounds: (u32, u32)) -> Option<Layer> {
        if self.status.width == 0 {
            return None;
        }
        match self
            .driver
            .as_mut()?
            .layer(bounds, self.status, self.controls.fit)
        {
            Ok(surface) => Some(surface),
            Err(_) => {
                self.status = Status::new("unavailable");
                self.driver = None;
                self.dirty = true;
                None
            }
        }
    }

    pub(crate) fn placeholder_pixels(&mut self) -> Option<Vec<u8>> {
        if !std::mem::take(&mut self.placeholder) {
            return None;
        }
        if !self.simulated {
            return Some(vec![0; 160 * 90 * 4]);
        }
        let x = self.status.position * 159 / self.status.duration;
        let mut pixels = Vec::with_capacity(160 * 90 * 4);
        for row in 0..90 {
            for col in 0..160 {
                let color = if col == x {
                    [255, 219, 92, 255]
                } else if (row / 10 + col / 10) % 2 == 0 {
                    [32, 70, 89, 255]
                } else {
                    [14, 35, 58, 255]
                };
                pixels.extend(color);
            }
        }
        Some(pixels)
    }

    /// Work a tick has still to report: a change it has not read, or a
    /// real player that is loading, playing or has an event waiting.
    fn unsettled(&self) -> bool {
        self.dirty
            || self.driver.as_ref().is_some_and(|player| {
                matches!(self.status.state, "loading" | "playing") || player.pending()
            })
    }

    /// Whether the pump must stay armed for this view. A spec's clip has
    /// no player, and while it plays it is work in hand as a real one is,
    /// though nothing about it changes until the spec's clock moves.
    fn busy(&self) -> bool {
        self.unsettled() || (self.simulated && self.status.state == "playing")
    }

    fn poll(&mut self) -> Option<String> {
        if !self.dirty && (!self.busy() || Instant::now() < self.next) {
            return None;
        }
        self.dirty = false;
        self.next = Instant::now() + Duration::from_millis(80);
        if let Some(driver) = self.driver.as_mut() {
            let next = driver
                .poll(self.controls)
                .unwrap_or_else(|_| Status::new("decode"));
            // Media Engine can temporarily lose the current frame during
            // buffering or a seek. Keep the visual attached and the clock
            // steady until the next sample. load() resets both on a new clip.
            self.status = if next.state == "loading" {
                Status {
                    state: "loading",
                    ..self.status
                }
            } else {
                next
            };
            if self.status.width == 0 && self.status.state != "loading" {
                self.driver = None;
            }
        }
        if self.sent == Some(self.status) {
            return None;
        }
        self.sent = Some(self.status);
        let Status {
            state,
            position,
            duration,
            width,
            height,
        } = self.status;
        Some(format!("{state},{position},{duration},{width},{height}"))
    }
}

enum Source {
    Empty,
    File(Option<FileSlice>),
    Asset(String),
}

impl Bridge {
    pub(crate) fn bind(
        &mut self,
        handles: &[u64],
        body: &mut Reader<'_>,
        simulated: bool,
    ) -> crate::Result<()> {
        let key = usize::try_from(body.u64()?).map_err(|_| "video binding overflow")?;
        let source = match (body.u8()?, handles) {
            (0, []) => Source::Empty,
            (1, []) => Source::Asset(body.str()?),
            (2, [token]) => Source::File(FileSlice::media(*token, body.u64()?, body.u64()?)),
            _ => return Err("invalid video binding".into()),
        };
        if let Some(view) = self.views.get(&key) {
            view.borrow_mut().load(source, simulated);
        }
        Ok(())
    }

    pub(crate) fn sync(&mut self, tree: &Tree) -> Vec<Event> {
        self.views
            .retain(|&key, _| tree.contains(key) && tree.node(key).listens(VIDEO_BIND_EVENT));
        let mut events = Vec::new();
        for key in tree.listening(VIDEO_BIND_EVENT) {
            let Some((node, listener)) = tree.mounted_event(key, VIDEO_BIND_EVENT) else {
                continue;
            };
            let controls = Controls::read(tree.node(key));
            let view = self.views.entry(key).or_insert_with(|| {
                events.push(Event::Turn {
                    node,
                    handler: listener.handler,
                    payload: key.to_string().into_bytes(),
                });
                Rc::new(RefCell::new(View::new(controls)))
            });
            let mut view = view.borrow_mut();
            if view.controls != controls {
                let seek = controls.seek != view.controls.seek;
                view.controls = controls;
                view.dirty = true;
                view.simulate(seek, 0);
            }
        }
        events
    }

    pub(crate) fn poll(&mut self) -> Vec<SceneWireEvent> {
        self.views
            .iter()
            .filter_map(|(&node, view)| {
                let payload = view.borrow_mut().poll()?;
                Some(SceneWireEvent {
                    node,
                    event: "video-status",
                    payload,
                })
            })
            .collect()
    }

    pub(crate) fn advance(&self, ms: u64) {
        for view in self.views.values() {
            view.borrow_mut().simulate(false, ms);
        }
    }

    pub(crate) fn busy(&self) -> bool {
        self.views.values().any(|view| view.borrow().busy())
    }

    /// Whether a spec's `await-work` has a view to wait for.
    pub(crate) fn unsettled(&self) -> bool {
        self.views.values().any(|view| view.borrow().unsettled())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rebuffering_keeps_the_last_frame_and_time_until_the_source_changes() {
        struct Buffering;
        impl Driver for Buffering {
            fn pending(&self) -> bool {
                false
            }
            fn poll(&mut self, _: Controls) -> windows_core::Result<Status> {
                Ok(Status::new("loading"))
            }
            fn layer(&mut self, _: (u32, u32), _: Status, _: Fit) -> windows_core::Result<Layer> {
                unreachable!()
            }
        }
        let mut view = View::new(Controls {
            playing: true,
            muted: true,
            rate: 1.,
            volume: 0.,
            fit: Fit::Contain,
            seek: Seek::None,
        });
        view.driver = Some(Box::new(Buffering));
        view.status = Status {
            state: "playing",
            position: 4567,
            duration: 10000,
            width: 1280,
            height: 720,
        };
        assert_eq!(view.poll().as_deref(), Some("loading,4567,10000,1280,720"));
        assert!(view.busy());
        view.dirty = true;
        assert_eq!(view.poll(), None);
        view.load(Source::Empty, false);
        assert_eq!(view.poll().as_deref(), Some("idle,0,0,0,0"));
    }

    #[test]
    fn virtual_clock_obeys_rate_pause_and_end() {
        let mut view = View::new(Controls {
            playing: true,
            muted: true,
            rate: 1.5,
            volume: 0.0,
            fit: Fit::Contain,
            seek: Seek::None,
        });
        view.simulated = true;
        view.status.duration = 10_000;
        view.simulate(false, 1_000);
        assert_eq!(view.status.position, 1_500);
        view.controls.playing = false;
        view.simulate(false, 500);
        assert_eq!(view.status.state, "paused");
        assert_eq!(view.status.position, 1_500);
        view.controls.seek = Seek::Position(1, 9_999);
        view.simulate(true, 0);
        view.controls.seek = Seek::Step(2, true);
        view.simulate(true, 0);
        assert_eq!((view.status.position, view.status.state), (10_000, "ended"));
        view.load(Source::Empty, true);
        assert_eq!(view.status, Status::new("idle"));
        assert!(
            view.placeholder_pixels()
                .unwrap()
                .iter()
                .all(|&byte| byte == 0)
        );
    }
}
