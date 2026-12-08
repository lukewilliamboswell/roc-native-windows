//! Writes paced lines to stdout, stderr or both.
//!
//! `paced LINES EVERY_MS WHICH [FLOOD_BYTES]`: first writes `FLOOD_BYTES`
//! bytes of `e` to stderr (default none), then `LINES` lines, one every
//! `EVERY_MS` milliseconds: `out N` to stdout when `WHICH` is `out` or
//! `both`, and `err N` to stderr when it is `err` or `both`. Each line is
//! flushed as it is written. Exits 0.

use std::io::Write;
use std::time::Duration;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let number = |i: usize| args.get(i).and_then(|a| a.parse::<u64>().ok()).unwrap_or(0);
    let lines = number(0);
    let every = Duration::from_millis(number(1));
    let which = args.get(2).map_or("both", String::as_str);
    let flood = number(3);
    let mut out = std::io::stdout().lock();
    let mut err = std::io::stderr().lock();
    let chunk = [b'e'; 4096];
    let mut left = flood;
    while left > 0 {
        let n = left.min(chunk.len() as u64) as usize;
        if err.write_all(&chunk[..n]).is_err() {
            break;
        }
        left -= n as u64;
    }
    let _ = err.flush();
    for i in 0..lines {
        if which != "err" {
            let _ = writeln!(out, "out {i}");
            let _ = out.flush();
        }
        if which != "out" {
            let _ = writeln!(err, "err {i}");
            let _ = err.flush();
        }
        if i + 1 < lines {
            std::thread::sleep(every);
        }
    }
}
