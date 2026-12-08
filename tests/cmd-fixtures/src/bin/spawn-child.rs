//! Starts a child of its own, then exits or stays.
//!
//! `spawn-child exit|stay CHILD_MS`: starts itself as `spawn-child --sleep
//! CHILD_MS`, with none of its own standard handles, writes `child PID` to
//! stdout, and then exits 0 (`exit`) or sleeps until it is ended (`stay`).
//! `--sleep MS` sleeps that long and exits 0.

use std::io::Write;
use std::process::{Command, Stdio};
use std::time::Duration;

// Leaving the child running is the point: the tests check what ends it.
#[allow(clippy::zombie_processes)]
fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let ms = |i: usize| {
        args.get(i)
            .and_then(|a| a.parse::<u64>().ok())
            .unwrap_or(60_000)
    };
    if args.first().map(String::as_str) == Some("--sleep") {
        std::thread::sleep(Duration::from_millis(ms(1)));
        return;
    }
    let me = std::env::current_exe().expect("own path");
    let child = Command::new(me)
        .args(["--sleep", &ms(1).to_string()])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("start the child");
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "child {}", child.id());
    let _ = out.flush();
    if args.first().map(String::as_str) == Some("stay") {
        loop {
            std::thread::sleep(Duration::from_secs(3600));
        }
    }
}
