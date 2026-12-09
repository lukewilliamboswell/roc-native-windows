//! Reads and writes driven byte by byte through arbitrary splits, with no
//! socket: whatever pieces the bytes arrive in and whatever sizes the job
//! asks for, the job gets the stream in order, within its bounds.

use host_net::io::{EndKind, Inbound, IoFailure, LineStep, Outbound, ReadStep, WriteStep};
use proptest::prelude::*;

/// Splits `bytes` at the given cut points, in order.
fn pieces(bytes: &[u8], cuts: &[usize]) -> Vec<Vec<u8>> {
    let mut at: Vec<usize> = cuts.iter().map(|c| c % (bytes.len() + 1)).collect();
    at.sort_unstable();
    let mut out = Vec::new();
    let mut prev = 0;
    for c in at.into_iter().chain([bytes.len()]) {
        out.push(bytes[prev..c].to_vec());
        prev = c;
    }
    out
}

fn end_kind() -> impl Strategy<Value = EndKind> {
    prop::sample::select(vec![EndKind::Clean, EndKind::Truncated, EndKind::Reset])
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 1024,
        failure_persistence: None,
        ..ProptestConfig::default()
    })]

    #[test]
    fn reads_return_the_stream_in_order(
        stream in prop::collection::vec(any::<u8>(), 0..200),
        cuts in prop::collection::vec(any::<usize>(), 0..12),
        asks in prop::collection::vec(0u64..40, 1..40),
        limit in 1usize..32,
        end in end_kind(),
    ) {
        let mut inbound = Inbound::new(limit);
        let mut arriving = pieces(&stream, &cuts).into_iter();
        let mut got = Vec::new();
        let mut failed = None;
        // Some asks are zero or past the limit; a 1 in every cycle keeps
        // the reader moving.
        let mut ask = asks.iter().copied().chain([1]).cycle();
        for _ in 0..10_000 {
            let n = ask.next().unwrap();
            match inbound.read(n) {
                ReadStep::Bytes(b) => {
                    prop_assert!(b.len() as u64 <= n);
                    prop_assert!(!b.is_empty() || n == 0);
                    got.extend(b);
                }
                ReadStep::Receive { max } => {
                    prop_assert!(max as u64 == n && max <= limit && max > 0);
                    // A piece may be larger than `max`, as a TLS record is.
                    match arriving.next() {
                        Some(piece) => inbound.on_received(&piece),
                        None => inbound.on_end(end),
                    }
                }
                ReadStep::Failed(IoFailure::TooLarge { limit: l }) => {
                    prop_assert!(n > limit as u64 && l == limit);
                }
                ReadStep::Failed(f) => {
                    failed = Some(f);
                    break;
                }
            }
        }
        prop_assert_eq!(got, stream);
        prop_assert_eq!(failed, Some(IoFailure::from(end)));
    }

    #[test]
    fn lines_split_on_newline_and_drop_cr(
        lines in prop::collection::vec("[a-z\r ]{0,6}", 0..12),
        trailing_newline in any::<bool>(),
        cuts in prop::collection::vec(any::<usize>(), 0..12),
    ) {
        let mut text = lines.join("\n");
        if trailing_newline && !lines.is_empty() {
            text.push('\n');
        }
        // Each line ended by a newline loses its `\r\n` or `\n`; a last
        // line with no newline is returned as it is, if it is not empty.
        let parts: Vec<&str> = text.split('\n').collect();
        let mut want: Vec<Vec<u8>> = parts[..parts.len() - 1]
            .iter()
            .map(|l| l.strip_suffix('\r').unwrap_or(l).as_bytes().to_vec())
            .collect();
        let last = parts[parts.len() - 1];
        if !last.is_empty() {
            want.push(last.as_bytes().to_vec());
        }
        let mut inbound = Inbound::new(8);
        let mut arriving = pieces(text.as_bytes(), &cuts).into_iter();
        let mut got = Vec::new();
        loop {
            match inbound.read_line() {
                LineStep::Line(l) => got.push(l),
                LineStep::Receive { max } => {
                    prop_assert!((1..=9).contains(&max));
                    match arriving.next() {
                        Some(piece) => inbound.on_received(&piece),
                        None => inbound.on_end(EndKind::Clean),
                    }
                }
                LineStep::Failed(IoFailure::Closed) => break,
                LineStep::Failed(f) => prop_assert!(false, "unexpected {:?}", f),
            }
        }
        prop_assert_eq!(got, want);
    }

    #[test]
    fn writes_send_each_byte_once_in_order(
        len in 0usize..300,
        chunk in 1usize..50,
        partial in prop::collection::vec(0usize..60, 1..20),
        stop_at in prop::option::of(0usize..40),
    ) {
        let mut out = Outbound::with_chunk(len, chunk);
        let mut sent_ranges = Vec::new();
        let mut partial = partial.iter().cycle();
        let mut steps = 0;
        let outcome = loop {
            let stop = stop_at.is_some_and(|s| steps >= s);
            steps += 1;
            match out.next(stop) {
                WriteStep::Send { start, end } => {
                    prop_assert!(end > start && end - start <= chunk && end <= len);
                    prop_assert_eq!(start, out.sent(), "contiguous");
                    let n = (*partial.next().unwrap()).min(end - start);
                    out.on_sent(n).unwrap();
                    sent_ranges.push(start..start + n);
                }
                WriteStep::Wait => prop_assert!(false, "no send was left in flight"),
                done => break done,
            }
            // Zero-byte sends forever are the shell's to end; cut them off.
            if steps > 10_000 {
                break WriteStep::Stopped { sent: out.sent() };
            }
        };
        // The bytes sent are exactly a prefix, with no gap and no repeat.
        let mut next = 0;
        for r in &sent_ranges {
            prop_assert_eq!(r.start, next);
            next = r.end;
        }
        match outcome {
            WriteStep::Done => prop_assert_eq!(next, len),
            WriteStep::Stopped { sent } => {
                prop_assert_eq!(sent, next);
                prop_assert!(sent < len);
            }
            other => prop_assert!(false, "unexpected {:?}", other),
        }
    }
}
