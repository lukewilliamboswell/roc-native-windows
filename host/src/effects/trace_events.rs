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

/// The answer to bytes that are not a name and a value.
const MALFORMED: u8 = 1;

/// Split the call's bytes into the event's name and its value: the name
/// with its length before it, then the encoded value to the end. The
/// encoding is JSON text. CBOR (roc-cbor) is the intended encoding once
/// the Roc compiler bug that affects it is fixed; the bytes after the name
/// are then that value's CBOR, and this is where they stop being text.
pub(crate) fn read(bytes: &[u8]) -> Option<(&str, &str)> {
    let mut reader = Reader::new(bytes);
    let name = reader.string().ok()?;
    let value = std::str::from_utf8(reader.rest()).ok()?;
    (!value.is_empty()).then_some((name, value))
}

/// Record the event in the trace, if a capture is recording. Returns
/// its `seq`, 0 when nothing recorded it.
fn record(name: &str, value: &str) -> u64 {
    if !observe::trace::on() {
        return 0;
    }
    job_trace(observe::trace::app_point(name.to_owned()))
        .bytes(value.len() as u64)
        .app_value(value)
        .emit()
}

/// Hosted as `roc_trace_event` (`platform/TraceHost.roc`): an empty
/// answer, or the byte 1 for bytes that are not an event.
#[unsafe(no_mangle)]
extern "C" fn roc_trace_event(event: RocList) -> RocList {
    // The call is its own record: no `hosted.` begin and end around it.
    job_effect_untraced(|| {
        let read = read(event.bytes()).map(|(name, value)| record(name, value));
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

    fn event(name: &str, value: &str) -> Vec<u8> {
        let mut bytes = (name.len() as u32).to_le_bytes().to_vec();
        bytes.extend_from_slice(name.as_bytes());
        bytes.extend_from_slice(value.as_bytes());
        bytes
    }

    #[test]
    fn an_event_is_a_name_and_the_bytes_of_a_value() {
        let value = r#"{"Add":"Roc"}"#;
        let bytes = event("list.action", value);
        assert_eq!(read(&bytes), Some(("list.action", value)));
        // A name with no value after it is not an event, nor is a value
        // that is not text.
        assert_eq!(read(&event("list.action", "")), None);
        let mut binary = event("list.action", "1");
        binary.push(0xff);
        assert_eq!(read(&binary), None);
        assert_eq!(read(&bytes[..6]), None);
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
