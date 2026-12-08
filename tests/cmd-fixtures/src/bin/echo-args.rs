//! Writes each argument it was given to stdout, as UTF-8, each followed by
//! a NUL, so a test can compare them byte for byte with what it passed.
//!
//! If `ECHO_ENV` is set, it also writes, to stderr, one line per variable
//! it names (separated by `;`): `NAME=value`, or `NAME unset`. If
//! `ECHO_TOUCH` names a file, it creates it first: the trace a test reads
//! to prove whether the program ran at all.

use std::io::Write;

fn main() {
    if let Some(path) = std::env::var_os("ECHO_TOUCH") {
        let _ = std::fs::write(path, b"ran");
    }
    let mut out = std::io::stdout().lock();
    for arg in std::env::args_os().skip(1) {
        let _ = out.write_all(arg.to_string_lossy().as_bytes());
        let _ = out.write_all(&[0]);
    }
    let _ = out.flush();
    if let Some(names) = std::env::var_os("ECHO_ENV") {
        let mut err = std::io::stderr().lock();
        for name in names.to_string_lossy().split(';') {
            let _ = match std::env::var_os(name) {
                Some(value) => writeln!(err, "{name}={}", value.to_string_lossy()),
                None => writeln!(err, "{name} unset"),
            };
        }
    }
}
