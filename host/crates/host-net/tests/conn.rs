//! A connection driven through arbitrary sequences of events, checking the
//! StartTLS guard, the end classification and the close states after each.

use host_net::budget::CLOSE_NOTIFY_MS;
use host_net::conn::{CloseStep, Connection, PeerSignal, StartTlsRefusal, Transport};
use host_net::io::{Inbound, IoFailure, LineStep, ReadStep};
use proptest::prelude::*;

#[derive(Clone, Debug)]
enum Event {
    Read(u64),
    ReadLine,
    Received(Vec<u8>),
    Peer(PeerSignal),
    ReceiveFailed,
    StartTls,
    TlsEstablished,
    BeginClose,
    CloseNotifySent,
    Tick(u64),
}

fn event() -> impl Strategy<Value = Event> {
    prop_oneof![
        3 => (0u64..12).prop_map(Event::Read),
        1 => Just(Event::ReadLine),
        3 => prop::collection::vec(prop::sample::select(b"ab\r\n".to_vec()), 0..6)
            .prop_map(Event::Received),
        1 => prop::sample::select(vec![PeerSignal::Fin, PeerSignal::CloseNotify, PeerSignal::Reset])
            .prop_map(Event::Peer),
        1 => Just(Event::ReceiveFailed),
        2 => Just(Event::StartTls),
        2 => Just(Event::TlsEstablished),
        1 => Just(Event::BeginClose),
        1 => Just(Event::CloseNotifySent),
        1 => (0u64..400).prop_map(Event::Tick),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 4096,
        failure_persistence: None,
        ..ProptestConfig::default()
    })]

    #[test]
    fn guards_hold_in_every_order(
        start_tls in any::<bool>(),
        events in prop::collection::vec(event(), 0..60),
    ) {
        let first = if start_tls { Transport::Tls } else { Transport::Plain };
        let mut c = Connection::new(first, Inbound::new(8));
        let mut now = 0u64;
        // Bytes the connection accepted, and bytes the job was given.
        let mut received: Vec<u8> = Vec::new();
        let mut delivered: Vec<u8> = Vec::new();
        let mut close_notify_seen = false;
        let mut notifies_sent = 0;
        let mut aborted = false;
        let mut close_begun = false;
        let mut lines_read = false;
        // The first end the input saw, as a read will report it.
        let mut expected_end: Option<IoFailure> = None;

        for e in events {
            match e {
                Event::Read(n) => {
                    if let Ok(ReadStep::Bytes(b)) = c.read(n) {
                        delivered.extend(b);
                    }
                }
                Event::ReadLine => {
                    if let Ok(LineStep::Line(_)) = c.read_line() {
                        // A line drops its terminator, so stop comparing
                        // delivered bytes once lines are read.
                        lines_read = true;
                    }
                }
                Event::Received(bytes) => {
                    if c.on_received(&bytes).is_ok() {
                        received.extend(&bytes);
                    }
                }
                Event::Peer(signal) => {
                    let before = c.transport();
                    let ok = c.on_peer(signal).is_ok();
                    prop_assert_eq!(
                        ok,
                        !(signal == PeerSignal::CloseNotify && before == Transport::Plain)
                    );
                    if ok && expected_end.is_none() {
                        expected_end = Some(match signal {
                            PeerSignal::Reset => IoFailure::Reset,
                            PeerSignal::CloseNotify => IoFailure::Closed,
                            PeerSignal::Fin if before == Transport::Plain => IoFailure::Closed,
                            PeerSignal::Fin if close_notify_seen => IoFailure::Closed,
                            PeerSignal::Fin => IoFailure::Truncated,
                        });
                    }
                    if ok && signal == PeerSignal::CloseNotify {
                        close_notify_seen = true;
                    }
                }
                Event::ReceiveFailed => {
                    if c.on_receive_failed(10054).is_ok() && expected_end.is_none() {
                        expected_end = Some(IoFailure::Unavailable(10054));
                    }
                }
                Event::StartTls => {
                    let buffered = c.buffered();
                    let receiving = c.receiving();
                    let was = c.transport();
                    match c.start_tls() {
                        Ok(()) => {
                            // The guard: nothing unread, nothing arriving.
                            prop_assert_eq!(buffered, 0);
                            prop_assert!(!receiving);
                            prop_assert_eq!(was, Transport::Plain);
                            prop_assert!(!c.is_closed());
                            prop_assert_eq!(c.transport(), Transport::Upgrading);
                        }
                        Err(StartTlsRefusal::UnreadPlaintext { bytes }) => {
                            prop_assert_eq!(bytes, buffered);
                            prop_assert!(bytes > 0);
                        }
                        Err(_) => prop_assert_eq!(c.transport(), was),
                    }
                }
                Event::TlsEstablished => {
                    let was = c.transport();
                    let ok = c.on_tls_established().is_ok();
                    prop_assert_eq!(ok, was == Transport::Upgrading);
                }
                Event::BeginClose => {
                    close_begun = true;
                    match c.begin_close(now) {
                        CloseStep::SendCloseNotify { deadline } => {
                            prop_assert_eq!(c.transport(), Transport::Tls);
                            prop_assert_eq!(deadline, now + CLOSE_NOTIFY_MS);
                            notifies_sent += 1;
                        }
                        CloseStep::Abort => aborted = true,
                        CloseStep::Wait => {}
                    }
                }
                Event::CloseNotifySent => {
                    if notifies_sent > 0 && !aborted {
                        prop_assert_eq!(c.on_close_notify_sent(), CloseStep::Abort);
                        aborted = true;
                    }
                }
                Event::Tick(dt) => {
                    now += dt;
                    if c.on_tick(now) == CloseStep::Abort {
                        aborted = true;
                    }
                }
            }

            // At most one close_notify, and only over TLS.
            prop_assert!(notifies_sent <= 1);
            // An aborted connection is closed and reads answer Closed.
            if aborted {
                prop_assert!(c.is_closed());
                prop_assert_eq!(c.read(1), Ok(ReadStep::Failed(IoFailure::Closed)));
                prop_assert_eq!(c.start_tls(), Err(StartTlsRefusal::Closed));
            }
            // The job got the received bytes in order and no others.
            prop_assert!(lines_read || received.starts_with(&delivered));
        }

        // How the input ended, once the buffer is drained: a FIN is clean
        // over TLS only after a close_notify.
        if close_begun {
            prop_assert_eq!(c.read(8), Ok(ReadStep::Failed(IoFailure::Closed)));
        } else if !c.receiving() {
            let last = loop {
                match c.read(8) {
                    Ok(ReadStep::Bytes(_)) => continue,
                    other => break other,
                }
            };
            match expected_end {
                Some(end) => prop_assert_eq!(last, Ok(ReadStep::Failed(end))),
                None => prop_assert_eq!(last, Ok(ReadStep::Receive { max: 8 })),
            }
        }
    }
}

#[test]
fn a_fin_over_tls_without_close_notify_is_truncation_in_every_order() {
    for notify_first in [false, true] {
        let mut c = Connection::new(Transport::Plain, Inbound::new(8));
        c.start_tls().unwrap();
        c.on_tls_established().unwrap();
        c.read(4).unwrap();
        c.on_received(b"xy").unwrap();
        if notify_first {
            c.on_peer(PeerSignal::CloseNotify).unwrap();
        }
        c.on_peer(PeerSignal::Fin).unwrap();
        assert_eq!(c.read(4), Ok(ReadStep::Bytes(b"xy".to_vec())));
        let want = if notify_first {
            IoFailure::Closed
        } else {
            IoFailure::Truncated
        };
        assert_eq!(c.read(4), Ok(ReadStep::Failed(want)));
    }
}
