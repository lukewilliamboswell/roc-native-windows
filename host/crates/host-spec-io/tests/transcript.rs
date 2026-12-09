//! Transcripts driven by arbitrary clients: however a client splits its
//! writes and sizes its reads, a faithful client is served the whole
//! transcript in order, and an unfaithful one is caught at the first byte
//! that differs. Fixtures survive a write and a read unchanged.

use host_net::io::{EndKind, IoFailure};
use host_spec_io::codes::{SimFailure, Unit};
use host_spec_io::fixture::{ConnectionScript, Line, NetEvent, TcpFixture, TlsOutcome};
use host_spec_io::net::{Admitted, Answer, Connected, Mode, Network, Opening, SimConnection};
use host_spec_io::transcript::Until;
use proptest::prelude::*;

struct Granted;

impl Admitted for Granted {
    fn endpoint(&self) -> (&str, u16) {
        ("server.test", 7)
    }
}

#[derive(Clone, Debug)]
enum Step {
    Send(Vec<u8>),
    Recv(Vec<u8>),
    Wait(u64),
}

fn frame() -> impl Strategy<Value = Vec<u8>> {
    prop::collection::vec(any::<u8>(), 1..24)
}

fn step() -> impl Strategy<Value = Step> {
    prop_oneof![
        3 => frame().prop_map(Step::Send),
        3 => frame().prop_map(Step::Recv),
        1 => (0u64..500).prop_map(Step::Wait),
    ]
}

fn script(steps: &[Step], tls: bool, end: Option<EndKind>) -> ConnectionScript {
    let mut conn = ConnectionScript::new(1);
    conn.tls = tls.then_some(TlsOutcome::Ok);
    for (i, step) in steps.iter().enumerate() {
        let event = match step {
            Step::Send(b) => NetEvent::Send(b.clone()),
            Step::Recv(b) => NetEvent::Recv(b.clone()),
            Step::Wait(ms) => NetEvent::Wait(*ms),
        };
        conn.events.push(Line { line: i + 2, event });
    }
    if let Some(end) = end {
        conn.events.push(Line {
            line: steps.len() + 2,
            event: NetEvent::End(end),
        });
    }
    conn
}

fn open(conn: ConnectionScript, tls: bool) -> Box<SimConnection> {
    let mut net = Network::new();
    net.script(
        "server.test",
        7,
        "server.tcp",
        TcpFixture {
            connections: vec![conn],
        },
    )
    .unwrap();
    let mode = if tls { Mode::Tls } else { Mode::Plain };
    match net.connect(&Granted, mode, 0) {
        Opening::At {
            outcome: Connected::Ok(c),
            ..
        } => c,
        other => panic!("{other:?}"),
    }
}

fn end_kind() -> impl Strategy<Value = Option<EndKind>> {
    prop::option::of(prop::sample::select(vec![
        EndKind::Clean,
        EndKind::Truncated,
        EndKind::Reset,
    ]))
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 2048,
        failure_persistence: None,
        ..ProptestConfig::default()
    })]

    /// A client that writes the expected bytes in any pieces, and reads with
    /// any bounds while time advances, receives exactly the server's bytes,
    /// then the end the transcript scripts, classified by host-net's rule.
    #[test]
    fn a_faithful_client_is_served_everything(
        steps in prop::collection::vec(step(), 0..12),
        tls in any::<bool>(),
        end in end_kind(),
        cuts in prop::collection::vec(1usize..9, 64),
        bounds in prop::collection::vec(1u64..16, 64),
    ) {
        let end = match end {
            Some(EndKind::Truncated) if !tls => Some(EndKind::Clean),
            other => other,
        };
        let mut c = open(script(&steps, tls, end), tls);
        let client: Vec<u8> = steps.iter().filter_map(|s| match s { Step::Send(b) => Some(b.clone()), _ => None }).flatten().collect();
        let server: Vec<u8> = steps.iter().filter_map(|s| match s { Step::Recv(b) => Some(b.clone()), _ => None }).flatten().collect();
        let mut written = 0;
        let mut got = Vec::new();
        let mut now = 0u64;
        let mut ending = None;
        for i in 0..400 {
            // Write ahead a little, then read.
            if written < client.len() {
                let n = cuts[i % cuts.len()].min(client.len() - written);
                prop_assert_eq!(c.write(&client[written..written + n], now), Answer::Ready(()));
                written += n;
            }
            match c.read(bounds[i % bounds.len()], now).unwrap() {
                Answer::Ready(bytes) => {
                    prop_assert!(!bytes.is_empty());
                    prop_assert!(bytes.len() as u64 <= bounds[i % bounds.len()]);
                    got.extend(bytes);
                }
                Answer::Failed(failure) => { ending = Some(failure); break; }
                Answer::Pending(Until::Time(at)) => { prop_assert!(at > now); now = at; }
                Answer::Pending(Until::Client { .. }) => prop_assert!(written < client.len()),
                Answer::Pending(Until::Silent) => {
                    if written == client.len() { break; }
                }
                Answer::Pending(other) => prop_assert!(false, "unexpected wait {:?}", other),
                Answer::Mismatch(m) => prop_assert!(false, "unexpected mismatch {}", m),
            }
        }
        prop_assert_eq!(got, server);
        let expected_end = end.map(|end| match end {
            EndKind::Clean => IoFailure::Closed,
            EndKind::Truncated => IoFailure::Truncated,
            EndKind::Reset => IoFailure::Reset,
        });
        prop_assert_eq!(ending, expected_end);
        prop_assert!(c.finished());
    }

    /// Changing one client byte is caught at that byte's offset, naming
    /// the send line that holds it, and nothing after it is taken.
    #[test]
    fn a_differing_byte_is_caught_where_it_differs(
        steps in prop::collection::vec(step(), 1..12),
        pick in any::<prop::sample::Index>(),
        flip in 1u8..=255,
        cut in 1usize..9,
    ) {
        let client: Vec<u8> = steps.iter().filter_map(|s| match s { Step::Send(b) => Some(b.clone()), _ => None }).flatten().collect();
        prop_assume!(!client.is_empty());
        let at = pick.index(client.len());
        let mut bad = client.clone();
        bad[at] ^= flip;
        // The send line that holds byte `at`.
        let mut start = 0;
        let mut line = 0;
        for (i, s) in steps.iter().enumerate() {
            if let Step::Send(b) = s {
                if at < start + b.len() { line = i + 2; break; }
                start += b.len();
            }
        }
        let mut c = open(script(&steps, false, None), false);
        let mut written = 0;
        let mismatch = loop {
            let n = cut.min(bad.len() - written);
            match c.write(&bad[written..written + n], 0) {
                Answer::Ready(()) => written += n,
                Answer::Mismatch(m) => break m,
                other => { prop_assert!(false, "{:?}", other); unreachable!() }
            }
            // Keep the server's side moving so writes are never blocked.
            let _ = c.read(64, u64::MAX / 2);
        };
        prop_assert_eq!(mismatch.offset, Some(at));
        prop_assert_eq!(mismatch.line, Some(line));
        prop_assert_eq!(mismatch.unit, Unit::Connection(1));
        prop_assert_eq!(c.write(&client[at..], 0), Answer::Failed(IoFailure::Reset));
        prop_assert!(SimFailure::Mismatch(mismatch).fails_spec());
    }

    /// A fixture written by the recorder's writer reads back the same.
    #[test]
    fn fixtures_round_trip(
        conns in prop::collection::vec(
            (prop::collection::vec(step(), 0..8), any::<bool>(), end_kind()),
            0..4,
        ),
    ) {
        let fixture = TcpFixture {
            connections: conns.iter().map(|(steps, tls, end)| {
                let end = match end { Some(EndKind::Truncated) if !tls => None, e => *e };
                let mut s = script(steps, *tls, end);
                s.line = 0;
                s.events.iter_mut().for_each(|e| e.line = 0);
                s
            }).collect(),
        };
        let mut again = TcpFixture::parse(&fixture.to_text()).unwrap();
        again.forget_lines();
        prop_assert_eq!(again, fixture);
    }
}
