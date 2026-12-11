//! One sampler per app. The pump owns delivery and cancellation. Only the
//! grant registration links the sampler, including the Windows API imports.

mod native;

use crate::wire::{put_str, service_answer};
use std::{cell::Cell, collections::BTreeMap, sync::mpsc};

pub(super) const SYSTEM: u16 = 300;
pub(super) const WATCH: u16 = 301;
pub(super) const PROCESSES: u16 = 302;
const FAILURE: u16 = 301;
const MAX_PROCESSES: usize = 2048;

type Launch = fn() -> Option<Sampler>;

thread_local! {
    static LAUNCH: Cell<Option<Launch>> = const { Cell::new(None) };
}

#[unsafe(no_mangle)]
pub(super) extern "C" fn roc_windows_register_telemetry() -> u8 {
    crate::grants::register(super::Feature::Telemetry, || {
        LAUNCH.set(Some(Sampler::launch))
    })
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Source {
    System,
    Processes,
}

impl Source {
    fn tag(self) -> u16 {
        match self {
            Self::System => SYSTEM,
            Self::Processes => PROCESSES,
        }
    }
}

struct Sampler {
    sample: mpsc::Sender<Source>,
    done: mpsc::Receiver<(Source, Option<Vec<u8>>)>,
}

impl Sampler {
    fn launch() -> Option<Self> {
        let (sample, requests) = mpsc::channel();
        let (send, done) = mpsc::channel();
        std::thread::Builder::new()
            .name("telemetry".into())
            .spawn(move || {
                super::lower_worker_thread_priority();
                let mut counters = native::Counters::default();
                for source in requests {
                    let payload = match source {
                        Source::System => counters.system().map(System::encode),
                        Source::Processes => counters.processes().map(encode_processes),
                    };
                    if send.send((source, payload)).is_err() {
                        break;
                    }
                }
            })
            .ok()?;
        Some(Self { sample, done })
    }
}

struct Request {
    source: Source,
    interval: Option<u32>,
    next: u64,
    waiting: bool,
}

#[derive(Default)]
pub(super) struct Pump {
    requests: BTreeMap<u32, Request>,
    sampler: Option<Sampler>,
    // At most one message per source can be queued, even when callers
    // repeatedly cancel and resubscribe during a slow driver call.
    pending: Vec<Source>,
}

impl Pump {
    pub(super) fn is_empty(&self) -> bool {
        self.requests.is_empty()
    }

    pub(super) fn has(&self, id: u32) -> bool {
        self.requests.contains_key(&id)
    }

    pub(super) fn cancel(&mut self, id: u32) -> bool {
        self.requests.remove(&id).is_some()
    }

    pub(super) fn request(
        &mut self,
        id: u32,
        kind: u16,
        interval: Option<u32>,
        simulated: bool,
    ) -> Result<(), Vec<u8>> {
        let launch = LAUNCH
            .get()
            .ok_or_else(|| service_answer(true, FAILURE, 0, &[253]))?;
        if self.requests.len() >= 64 {
            return Err(service_answer(true, FAILURE, 0, &[2]));
        }
        if !simulated && self.sampler.is_none() {
            self.sampler = Some(launch().ok_or_else(|| service_answer(true, FAILURE, 0, &[1]))?);
        }
        let source = if kind == PROCESSES {
            Source::Processes
        } else {
            Source::System
        };
        self.requests.insert(
            id,
            Request {
                source,
                interval,
                next: 0,
                waiting: false,
            },
        );
        Ok(())
    }

    pub(super) fn poll(&mut self, now: u64, simulated: bool, answers: &mut Vec<(u32, Vec<u8>)>) {
        if let Some(sampler) = &self.sampler {
            loop {
                match sampler.done.try_recv() {
                    Ok((source, payload)) => {
                        self.pending.retain(|&s| s != source);
                        Self::deliver(&mut self.requests, source, payload, now, answers);
                    }
                    Err(mpsc::TryRecvError::Empty) => break,
                    Err(mpsc::TryRecvError::Disconnected) => {
                        self.sampler = None;
                        self.pending.clear();
                        for id in std::mem::take(&mut self.requests).into_keys() {
                            answers.push((id, service_answer(true, FAILURE, 0, &[1])));
                        }
                        return;
                    }
                }
            }
        }
        for source in [Source::System, Source::Processes] {
            if self.pending.contains(&source) {
                continue;
            }
            let mut due = false;
            for request in self.requests.values_mut() {
                if request.source == source && request.next <= now {
                    request.waiting = true;
                    due = true;
                }
            }
            if due {
                if simulated {
                    Self::deliver(
                        &mut self.requests,
                        source,
                        Some(fixture(source, now)),
                        now,
                        answers,
                    );
                } else if self
                    .sampler
                    .as_ref()
                    .is_some_and(|s| s.sample.send(source).is_ok())
                {
                    self.pending.push(source);
                } else {
                    Self::deliver(&mut self.requests, source, None, now, answers);
                }
            }
        }
    }

    fn deliver(
        requests: &mut BTreeMap<u32, Request>,
        source: Source,
        payload: Option<Vec<u8>>,
        now: u64,
        answers: &mut Vec<(u32, Vec<u8>)>,
    ) {
        requests.retain(|&id, request| {
            if request.source != source || !request.waiting {
                return true;
            }
            let Some(body) = &payload else {
                answers.push((id, service_answer(true, FAILURE, 0, &[1])));
                return false;
            };
            answers.push((
                id,
                service_answer(request.interval.is_none(), source.tag(), 0, body),
            ));
            if let Some(interval) = request.interval {
                request.next = now.saturating_add(u64::from(interval));
                request.waiting = false;
                true
            } else {
                false
            }
        });
    }
}

struct System {
    cpu: f32,
    cores: Vec<f32>,
    used: u64,
    total: u64,
    commit: u64,
    limit: u64,
    uptime: u64,
    read: u64,
    write: u64,
    received: u64,
    sent: u64,
    gpus: Vec<Gpu>,
}

struct Gpu {
    name: String,
    used: u64,
    budget: u64,
}

impl System {
    fn encode(self) -> Vec<u8> {
        let mut bytes = self.cpu.to_le_bytes().to_vec();
        for value in [
            self.used,
            self.total,
            self.commit,
            self.limit,
            self.uptime,
            self.read,
            self.write,
            self.received,
            self.sent,
        ] {
            bytes.extend(value.to_le_bytes());
        }
        bytes.extend((self.cores.len() as u32).to_le_bytes());
        for cpu in self.cores {
            bytes.extend(cpu.to_le_bytes());
        }
        bytes.extend((self.gpus.len() as u32).to_le_bytes());
        for gpu in self.gpus {
            put_str(&mut bytes, &gpu.name);
            bytes.extend(gpu.used.to_le_bytes());
            bytes.extend(gpu.budget.to_le_bytes());
        }
        bytes
    }
}

#[derive(Default)]
struct Process {
    id: u32,
    parent: u32,
    name: String,
    cpu: f32,
    working: u64,
    private: u64,
    threads: u32,
    handles: u32,
}

fn encode_processes(processes: Vec<Process>) -> Vec<u8> {
    let mut bytes = (processes.len() as u32).to_le_bytes().to_vec();
    for p in processes {
        bytes.extend(p.id.to_le_bytes());
        bytes.extend(p.parent.to_le_bytes());
        bytes.extend(p.cpu.to_le_bytes());
        bytes.extend(p.working.to_le_bytes());
        bytes.extend(p.private.to_le_bytes());
        bytes.extend(p.threads.to_le_bytes());
        bytes.extend(p.handles.to_le_bytes());
        put_str(&mut bytes, &p.name);
    }
    bytes
}

fn fixture(source: Source, now: u64) -> Vec<u8> {
    const MIB: u64 = 1 << 20;
    let tick = now / 250 % 40;
    match source {
        Source::System => {
            let cpu = 25.0 + tick as f32;
            System {
                cpu,
                cores: vec![cpu - 10.0, cpu + 10.0],
                used: (4096 + tick) * MIB,
                total: 16384 * MIB,
                commit: 8192 * MIB,
                limit: 24576 * MIB,
                uptime: 3600000_u64.saturating_add(now),
                read: tick * MIB,
                write: MIB,
                received: 2 * MIB,
                sent: tick * 1024,
                gpus: vec![Gpu {
                    name: "Spec GPU".into(),
                    used: 512 * MIB,
                    budget: 4096 * MIB,
                }],
            }
            .encode()
        }
        Source::Processes => encode_processes(vec![
            Process {
                id: 4,
                name: "System".into(),
                threads: 100,
                ..Process::default()
            },
            Process {
                id: 12,
                parent: 4,
                name: "explorer.exe".into(),
                cpu: 2.0,
                working: 256 * MIB,
                private: 32 * MIB,
                threads: 8,
                handles: 1024,
            },
            Process {
                id: 23,
                parent: 12,
                name: "roc.exe".into(),
                cpu: 23.0 + tick as f32,
                working: 128 * MIB,
                private: 96 * MIB,
                threads: 4,
                handles: 64,
            },
        ]),
    }
}
