//! A deterministic line editor for specs. Commands come in terminal bytes,
//! including carriage return and ^C. No program or profile ever runs.

use super::{
    CLOSED, COORD, READ_CHUNK, Session, UNAVAILABLE, Use, WRONG_CONTEXT, Waiter, lookup, preempt,
    process,
};
use host_reactor::wait::WakeCause;
use std::collections::VecDeque;
use std::sync::Mutex;

const PROMPT: &[u8] = b"\x1b[32mtest>\x1b[0m ";
struct State {
    output: VecDeque<u8>,
    line: Vec<u8>,
    exit: Option<u32>,
    waiter: Option<Waiter>,
}

pub(super) struct Terminal(Mutex<State>);

impl Terminal {
    pub(super) fn new() -> Self {
        Self(Mutex::new(State {
            output: PROMPT.iter().copied().collect(),
            line: Vec::new(),
            exit: None,
            waiter: None,
        }))
    }

    fn emit(&self, f: impl FnOnce(&mut State)) -> Result<(), u8> {
        let waiter = {
            let mut state = self.0.lock().unwrap();
            if state.exit.is_some() {
                return Err(CLOSED);
            }
            f(&mut state);
            state.waiter.take()
        };
        if let Some(waiter) = waiter {
            waiter.fire(WakeCause::Ready);
        }
        Ok(())
    }

    pub(super) fn resize(&self, size: COORD) -> Result<(), u8> {
        self.emit(|state| {
            if state.output.len() < host_cmd::pipes::STREAM_CAPACITY {
                state
                    .output
                    .extend(format!("\r\n{}x{}\r\n", size.X, size.Y).bytes());
                state.output.extend(PROMPT);
            }
        })
    }

    pub(super) fn exit(&self, code: u32) {
        let _ = self.emit(|state| state.exit = Some(code));
    }

    pub(super) fn write(&self, bytes: &[u8]) -> Result<(), u8> {
        let mut overflow = false;
        self.emit(|state| {
            for &byte in bytes {
                if state.output.len() >= host_cmd::pipes::STREAM_CAPACITY
                    || state.line.len() > READ_CHUNK
                {
                    overflow = true;
                    state.line.clear();
                    break;
                }
                match byte {
                    b'\r' | 3 => {
                        if byte == 3 {
                            state.output.extend(b"^C");
                        }
                        state.output.extend(b"\r\n");
                        if byte == b'\r' && state.line == b"cls" {
                            state.output.extend(b"\x1b[2J\x1b[H");
                        }
                        if byte == b'\r' && state.line == b"exit" {
                            state.exit = Some(0);
                            break;
                        }
                        if byte == b'\r'
                            && let Some(text) = state.line.strip_prefix(b"echo ")
                        {
                            state.output.extend(text);
                            state.output.extend(b"\r\n");
                        }
                        state.line.clear();
                        state.output.extend(PROMPT);
                    }
                    8 | 127 => {
                        if state.line.pop().is_some() {
                            state.output.extend(b"\x08 \x08");
                        }
                    }
                    _ => {
                        state.line.push(byte);
                        state.output.push_back(byte);
                    }
                }
            }
        })?;
        if overflow { Err(UNAVAILABLE) } else { Ok(()) }
    }
}

fn inspect<T>(token: u64, f: impl FnOnce(&mut State) -> T) -> Result<T, u8> {
    let session = lookup(token, Use::Read)?;
    let Session::Scripted(terminal) = &*session else {
        return Err(CLOSED);
    };
    let mut state = terminal.0.lock().unwrap();
    Ok(f(&mut state))
}

fn await_ready(token: u64, ready: fn(&State) -> bool) -> Result<(), u8> {
    while !inspect(token, |state| ready(state))? {
        let registration = preempt::wait_register().map_err(|_| WRONG_CONTEXT)?;
        let seq = registration.seq;
        let registration = Waiter::of(registration);
        crate::effects::waits::waiting_for_input(&registration);
        let mut waiter = Some(registration);
        let _ = inspect(token, |state| {
            if !ready(state) {
                state.waiter = waiter.take();
            }
        });
        if let Some(waiter) = waiter {
            waiter.fire(WakeCause::Ready);
        }
        let _ = preempt::wait_park(seq);
    }
    Ok(())
}

pub(super) fn read(token: u64, reserve: impl Fn(usize)) -> Result<process::Read, u8> {
    await_ready(token, |state| {
        !state.output.is_empty() || state.exit.is_some()
    })?;
    let len = inspect(token, |state| state.output.len().min(READ_CHUNK))?;
    if len == 0 {
        return Ok(process::Read::End);
    }
    reserve(len);
    inspect(token, |state| {
        process::Read::Bytes(state.output.drain(..len).collect())
    })
}

pub(super) fn wait(token: u64) -> Result<u32, u8> {
    await_ready(token, |state| state.exit.is_some())?;
    inspect(token, |state| state.exit.unwrap())
}
