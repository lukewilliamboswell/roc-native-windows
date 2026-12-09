//! Reads its input until it is closed, writes it back to stdout, and then
//! writes `read N bytes` to stderr.
//!
//! `read-stdin [EXIT_CODE]`: exits with `EXIT_CODE` (default 0).

use std::io::{Read, Write};

fn main() {
    let code = std::env::args()
        .nth(1)
        .and_then(|a| a.parse::<i32>().ok())
        .unwrap_or(0);
    let mut input = Vec::new();
    let _ = std::io::stdin().lock().read_to_end(&mut input);
    let _ = std::io::stdout().lock().write_all(&input);
    let _ = writeln!(std::io::stderr().lock(), "read {} bytes", input.len());
    std::process::exit(code);
}
