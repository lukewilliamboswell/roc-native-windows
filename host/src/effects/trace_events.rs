//! App events from worker tasks: `Trace.event!` (`platform/Trace.roc`).
//!
//! A worker task's code may run effects, so it records an event with one:
//! the hosted call `roc_trace_event`. The event lands in the observatory's
//! trace as a point with scope `app`, about the task's effect and inside
//! its run, numbered at the moment of the call. Page code is pure and
//! records its events with a command instead (`window::recording`).
//!
//! The call does nothing when no capture is recording, and is permitted in
//! every context: it changes nothing the app can observe.

use super::preempt;
use super::workers::{job_effect_untraced, job_trace, reserve_bytes_for_list};
use crate::abi::RocList;
use crate::observe;
use crate::wire::Reader;

/// The answer to bytes that are not a name and a JSON value.
const MALFORMED: u8 = 1;

/// Split the call's bytes into the event's name and its JSON value.
fn read(bytes: &[u8]) -> Option<(&str, &str)> {
    let mut reader = Reader::new(bytes);
    let name = reader.string().ok()?;
    let json = reader.string().ok()?;
    reader.done().then_some((name, json))
}

/// Record the event in the trace, if a capture is recording. Returns
/// its `seq`, 0 when nothing recorded it.
fn record(name: &str, json: &str) -> u64 {
    if !observe::trace::on() {
        return 0;
    }
    job_trace(observe::trace::app_point(name.to_owned()))
        .bytes(json.len() as u64)
        .payload(observe::json::Object::new().data_json("value", json))
        .emit()
}

/// Hosted as `roc_trace_event` (`platform/TraceHost.roc`): an empty
/// answer, or the byte 1 for bytes that are not an event.
#[unsafe(no_mangle)]
extern "C" fn roc_trace_event(event: RocList) -> RocList {
    // The call is its own record: no `hosted.` begin and end around it.
    job_effect_untraced(|| {
        let read = read(event.bytes()).map(|(name, json)| record(name, json));
        // SAFETY: The caller transferred one reference to `event`.
        unsafe { event.release_bytes() };
        match read {
            Some(_) => RocList::EMPTY,
            None => {
                preempt::gate_reserve(reserve_bytes_for_list(1));
                RocList::try_owned_bytes(&[MALFORMED]).unwrap_or(RocList::EMPTY)
            }
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn event(name: &str, json: &str) -> Vec<u8> {
        let mut bytes = Vec::new();
        for text in [name, json] {
            bytes.extend_from_slice(&(text.len() as u32).to_le_bytes());
            bytes.extend_from_slice(text.as_bytes());
        }
        bytes
    }

    #[test]
    fn an_event_is_a_name_and_a_json_value() {
        let bytes = event("list.action", r#"{"Add":"Roc"}"#);
        assert_eq!(read(&bytes), Some(("list.action", r#"{"Add":"Roc"}"#)));
        assert_eq!(read(&bytes[..bytes.len() - 1]), None);
        let mut trailing = bytes.clone();
        trailing.push(0);
        assert_eq!(read(&trailing), None);
        assert_eq!(read(&[]), None);
    }

    #[test]
    fn recording_off_answers_and_records_nothing() {
        let _session = crate::observe::tests::session_lock();
        assert_eq!(record("list.action", "1"), 0);
        let answer = roc_trace_event(RocList::owned_bytes(&event("a", "1")));
        assert!(answer.bytes().is_empty());
        let answer = roc_trace_event(RocList::owned_bytes(b"\x09"));
        assert_eq!(answer.bytes(), [MALFORMED]);
        // SAFETY: The test owns the answer.
        unsafe { answer.release_bytes() };
    }
}
