//! ConPTY sessions share Cmd's job containment, reactor and bounded byte
//! buffers. Only a session owns the shell. Splitting off a writer gives a
//! different job exclusive access to input without prolonging the shell.

mod fixture;
mod native;

use super::{
    Answer, CLOSED, CONTRACT, Detail, Failure, NOT_GRANTED, READ_CHUNK, Small, UNAVAILABLE,
    WRONG_CONTEXT, cap_limit_from_sentinel, done, in_task, launch, process, respond, simulated,
    too_many,
};
use crate::abi::{RocBox, RocList};
use crate::effects::handles::{heap, memory};
use crate::effects::preempt;
use crate::effects::reactor::{OpCell, Waiter};
use crate::effects::workers::{job_effect, reserve_bytes_for_list, with_job_run};
use host_cmd::{
    Stream,
    request::{self, Request},
};
use host_handles::slot::{Destroy, KindSpec, Sharing};
use host_handles::table::KindTable;
use host_handles::token::{Kind, Token};
use host_policy::grants::Feature;
use std::sync::{Arc, LazyLock, OnceLock, Weak, mpsc};
use windows_sys::Win32::System::Console::COORD;

const KIND: Kind = Kind(85);
const INVALID_SIZE: u8 = 122;
type Launcher = fn(&Request, COORD) -> Result<Session, launch::Refused>;
static LAUNCH: OnceLock<Launcher> = OnceLock::new();
static TABLE: LazyLock<Arc<KindTable<Slot>>> = LazyLock::new(|| {
    let table = Arc::new(KindTable::new(
        KindSpec {
            kind: KIND,
            global_cap: 128,
            per_owner_cap: 64,
            sharing: Sharing::Exclusive,
            resource_byte_cap: 0,
        },
        memory(),
    ));
    heap().register(table.clone());
    table
});

enum Slot {
    Vacant,
    Reader { session: Arc<Session>, split: bool },
    Writer(Weak<Session>),
}

enum Session {
    Live {
        shared: Arc<process::Shared>,
        sender: mpsc::Sender<Console>,
        resize: Arc<OpCell>,
    },
    Scripted(fixture::Terminal),
}

enum Console {
    Resize(COORD, Arc<OpCell>),
    Close,
}

impl Destroy for Slot {
    fn destroy(self: Box<Self>) {
        if let Slot::Reader { session, .. } = *self {
            match &*session {
                Session::Live { shared, .. } => shared.terminate(),
                Session::Scripted(terminal) => terminal.exit(1),
            }
        }
    }
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_pty() -> u8 {
    crate::grants::register(Feature::Pty, || {
        LAUNCH.get_or_init(|| native::start);
        LazyLock::force(&TABLE);
    })
}

#[cfg(test)]
thread_local! {
    pub(super) static GRANTED: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

fn admitted() -> Result<Launcher, u8> {
    in_task()?;
    #[cfg(test)]
    if GRANTED.get() {
        return Ok(native::start);
    }
    if !crate::grants::sealed().is_some_and(|g| g.has(Feature::Pty)) {
        return Err(NOT_GRANTED);
    }
    LAUNCH.get().copied().ok_or(NOT_GRANTED)
}

#[unsafe(no_mangle)]
pub(super) extern "C" fn roc_pty_mint() -> RocBox {
    job_effect(|| {
        super::slot_box(
            admitted()
                .ok()
                .map(|_| super::mint_slot(&TABLE, || Slot::Vacant)),
        )
    })
}

fn access<T>(raw: u64, f: impl FnOnce(&mut Slot) -> Result<T, u8>) -> Result<T, u8> {
    let token = Token(raw);
    if token.kind() != KIND {
        return Err(CLOSED);
    }
    with_job_run(|run| TABLE.with(token, &|owner| run.may_use(raw, owner), f))
        .map_err(|_| CLOSED)?
}

#[derive(Clone, Copy)]
enum Use {
    Read,
    Input,
    Kill,
}

fn lookup(token: u64, purpose: Use) -> Result<Arc<Session>, u8> {
    access(token, |slot| match slot {
        Slot::Reader { split: true, .. } if matches!(purpose, Use::Input) => Err(CLOSED),
        Slot::Reader { session, .. } => Ok(session.clone()),
        Slot::Writer(session) if !matches!(purpose, Use::Read) => session.upgrade().ok_or(CLOSED),
        _ => Err(CLOSED),
    })
}

fn real(token: u64) -> Result<Arc<process::Shared>, u8> {
    match &*lookup(token, Use::Kill)? {
        Session::Live { shared, .. } => Ok(shared.clone()),
        _ => Err(CLOSED),
    }
}

#[cfg(test)]
pub(super) fn terminal_pid(token: u64) -> u32 {
    real(token).expect("a live console").pid()
}

fn size(columns: u16, rows: u16) -> Result<COORD, u8> {
    if columns == 0 || rows == 0 || columns > i16::MAX as u16 || rows > i16::MAX as u16 {
        return Err(INVALID_SIZE);
    }
    Ok(COORD {
        X: columns as i16,
        Y: rows as i16,
    })
}

#[unsafe(no_mangle)]
pub(super) extern "C" fn roc_pty_spawn(
    token: u64,
    bytes: RocList,
    columns: u16,
    rows: u16,
) -> RocList {
    job_effect(|| {
        let decoded = request::decode(bytes.bytes());
        // SAFETY: The caller transferred one reference to the request.
        unsafe { bytes.release_bytes() };
        respond((|| {
            let start = admitted()?;
            let request = decoded.map_err(|_| CONTRACT)?;
            let size = size(columns, rows)?;
            if Token(token).kind() != KIND {
                return Err(too_many(cap_limit_from_sentinel(token)));
            }
            access(token, |slot| match slot {
                Slot::Vacant => Ok(()),
                _ => Err(CLOSED),
            })?;
            preempt::mark_active_run();
            let session = if crate::spec::io::with(|_| ()).is_some() {
                simulated::check(&request)?;
                Session::Scripted(fixture::Terminal::new())
            } else {
                start(&request, size)?
            };
            let session = Arc::new(session);
            if let Err(error) = access(token, |slot| {
                *slot = Slot::Reader {
                    session: session.clone(),
                    split: false,
                };
                Ok(())
            }) {
                if let Session::Live { shared, .. } = &*session {
                    shared.terminate();
                }
                return Err(error.into());
            }
            Ok(done())
        })())
    })
}

#[unsafe(no_mangle)]
pub(super) extern "C" fn roc_pty_writer(token: u64, writer: u64) -> RocList {
    job_effect(|| {
        respond((|| {
            in_task()?;
            if Token(writer).kind() != KIND {
                return Err(too_many(cap_limit_from_sentinel(writer)));
            }
            let session = lookup(token, Use::Input)?;
            access(writer, |slot| match slot {
                Slot::Vacant => {
                    *slot = Slot::Writer(Arc::downgrade(&session));
                    Ok(())
                }
                _ => Err(CLOSED),
            })?;
            preempt::mark_active_run();
            access(token, |slot| match slot {
                Slot::Reader { split, .. } => {
                    *split = true;
                    Ok(())
                }
                _ => Err(CLOSED),
            })?;
            Ok(done())
        })())
    })
}

#[unsafe(no_mangle)]
pub(super) extern "C" fn roc_pty_read(token: u64) -> RocList {
    job_effect(|| {
        respond((|| {
            in_task()?;
            preempt::mark_active_run();
            let reserve = |n| preempt::gate_reserve(reserve_bytes_for_list(1 + n));
            let scripted = matches!(*lookup(token, Use::Read)?, Session::Scripted(_));
            let answer = if scripted {
                fixture::read(token, reserve)?
            } else {
                process::read(real, token, Stream::Stdout, READ_CHUNK, reserve)?
            };
            match answer {
                process::Read::Bytes(bytes) => {
                    let mut output = Vec::with_capacity(1 + bytes.len());
                    output.push(0);
                    output.extend(bytes);
                    Ok(Answer::Reserved(output))
                }
                process::Read::End => Ok(Answer::Small(Small::of(&[1]))),
                process::Read::Failed(code) => Err(Failure {
                    code: UNAVAILABLE,
                    detail: Detail::U32(code),
                }),
            }
        })())
    })
}

#[unsafe(no_mangle)]
pub(super) extern "C" fn roc_pty_write(token: u64, bytes: RocList) -> RocList {
    job_effect(|| {
        let bytes_copy = bytes.bytes().to_vec();
        // SAFETY: The caller transferred one reference to the input.
        unsafe { bytes.release_bytes() };
        respond((|| {
            in_task()?;
            preempt::mark_active_run();
            {
                let session = lookup(token, Use::Input)?;
                if let Session::Scripted(terminal) = &*session {
                    terminal.write(&bytes_copy)?;
                    return Ok(done());
                }
            }
            process::write(real, token, bytes_copy)?;
            Ok(done())
        })())
    })
}

#[unsafe(no_mangle)]
pub(super) extern "C" fn roc_pty_resize(token: u64, columns: u16, rows: u16) -> RocList {
    job_effect(|| respond(resize(token, columns, rows)))
}

fn resize(token: u64, columns: u16, rows: u16) -> Result<Answer, Failure> {
    in_task()?;
    let size = size(columns, rows)?;
    preempt::mark_active_run();
    {
        let session = lookup(token, Use::Input)?;
        match &*session {
            Session::Scripted(terminal) => {
                terminal.resize(size)?;
                return Ok(done());
            }
            Session::Live {
                shared,
                sender,
                resize,
            } => {
                // The exit callback enqueues Close under this lock. A queued
                // resize must reach the console before that final message.
                let state = shared.lock();
                if state.exit.is_some() {
                    return Err(CLOSED.into());
                }
                resize.reset();
                sender
                    .send(Console::Resize(size, resize.clone()))
                    .map_err(|_| CLOSED)?;
            }
        }
    }
    let registration = preempt::wait_register().map_err(|_| WRONG_CONTEXT)?;
    let seq = registration.seq;
    let waiter = Waiter::of(registration);
    match lookup(token, Use::Input).as_deref() {
        Ok(Session::Live { resize, .. }) => resize.wait_with(waiter),
        _ => waiter.fire(host_reactor::wait::WakeCause::Ready),
    }
    let _ = preempt::wait_park(seq);
    let session = lookup(token, Use::Input)?;
    let Session::Live { resize, .. } = &*session else {
        return Err(CONTRACT.into());
    };
    resize.done().ok_or(CLOSED)?.map_err(|code| Failure {
        code: UNAVAILABLE,
        detail: Detail::U32(code),
    })?;
    Ok(done())
}

#[unsafe(no_mangle)]
pub(super) extern "C" fn roc_pty_wait(token: u64) -> RocList {
    job_effect(|| {
        respond((|| {
            in_task()?;
            preempt::mark_active_run();
            let scripted = matches!(*lookup(token, Use::Read)?, Session::Scripted(_));
            let code = if scripted {
                fixture::wait(token)?
            } else {
                process::wait(real, token)?
            };
            let mut answer = Small::of(&[0]);
            answer.extend(&code.to_le_bytes());
            Ok(Answer::Small(answer))
        })())
    })
}

#[unsafe(no_mangle)]
pub(super) extern "C" fn roc_pty_kill(token: u64) -> RocList {
    job_effect(|| {
        respond(in_task().map_err(Failure::from).map(|()| {
            preempt::mark_active_run();
            match lookup(token, Use::Kill).as_deref() {
                Ok(Session::Live { shared, .. }) => shared.kill(),
                Ok(Session::Scripted(terminal)) => terminal.exit(1),
                Err(_) => {}
            }
            done()
        }))
    })
}
