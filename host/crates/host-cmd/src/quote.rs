//! Building a Windows command line from a program and its arguments.
//!
//! A Windows process receives one string, not a list. Most programs split it
//! back into arguments with the Microsoft C runtime's rules, the same rules
//! `CommandLineToArgvW` follows for everything after the program name. This
//! module quotes each argument so that those rules give it back exactly.
//!
//! The quoting is ported from the Rust standard library's audited Windows
//! implementation (`library/std/src/sys/args/windows.rs`, `append_arg`, and
//! `library/std/src/sys/process/windows.rs`, `make_command_line`), as of Rust
//! 1.98.1. That code is dual-licensed under the MIT and Apache 2.0 licences;
//! see `THIRD_PARTY_LICENSES.md`. Copyright The Rust Project Developers.
//!
//! What differs from the original:
//!
//! - Input is `&str`, since a Roc `Str` is always valid UTF-8, and output is
//!   UTF-16 code units ready for `CreateProcessW`.
//! - There is no `Raw` argument and no forced quoting: every argument is
//!   quoted only when it must be, and always escaped.
//! - An error is a typed [`QuoteError`], not an `io::Error`.
//!
//! Batch files are not handled here: `cmd.exe` parses differently, and the
//! platform refuses to launch one directly (see [`crate::program`]).

/// Why a command line could not be built. Nothing was started.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum QuoteError {
    /// The program is empty.
    EmptyProgram,
    /// The program contains a `"`. No Windows file name can, and the program
    /// name is parsed with no escapes, so it could not be represented.
    QuoteInProgram,
    /// The program or the argument at this index contains a NUL, which would
    /// end the command line early. `None` means the program.
    Nul { argument: Option<usize> },
}

/// The command line `CreateProcessW` takes as `lpCommandLine`, without its
/// terminating NUL.
///
/// The program is always quoted, so a child that parses its own name sees
/// the whole path even when it holds spaces. The shell passes the same
/// program as `lpApplicationName`, so this string never decides which file
/// runs.
pub fn command_line(program: &str, args: &[&str]) -> Result<Vec<u16>, QuoteError> {
    if program.is_empty() {
        return Err(QuoteError::EmptyProgram);
    }
    if program.contains('\0') {
        return Err(QuoteError::Nul { argument: None });
    }
    if program.contains('"') {
        return Err(QuoteError::QuoteInProgram);
    }
    let mut cmd: Vec<u16> =
        Vec::with_capacity(program.len() + 2 + args.iter().map(|arg| arg.len() + 3).sum::<usize>());
    cmd.push(u16::from(b'"'));
    cmd.extend(program.encode_utf16());
    cmd.push(u16::from(b'"'));
    for (index, arg) in args.iter().enumerate() {
        if arg.contains('\0') {
            return Err(QuoteError::Nul {
                argument: Some(index),
            });
        }
        cmd.push(u16::from(b' '));
        append_arg(&mut cmd, arg);
    }
    Ok(cmd)
}

/// Appends one argument, quoted if it is empty or holds a space or tab, and
/// with backslashes and quotes escaped so the C runtime's rules give it back
/// unchanged. The caller has checked it holds no NUL.
fn append_arg(cmd: &mut Vec<u16>, arg: &str) {
    // An empty argument must be quoted, or the child would never see it.
    let quote = arg.is_empty() || arg.bytes().any(|c| c == b' ' || c == b'\t');
    if quote {
        cmd.push(u16::from(b'"'));
    }

    let mut backslashes: usize = 0;
    for x in arg.encode_utf16() {
        if x == u16::from(b'\\') {
            backslashes += 1;
        } else {
            if x == u16::from(b'"') {
                // Add n+1 backslashes to total 2n+1 before an inner '"'.
                cmd.extend((0..=backslashes).map(|_| u16::from(b'\\')));
            }
            backslashes = 0;
        }
        cmd.push(x);
    }

    if quote {
        // Add n backslashes to total 2n before the closing '"'.
        cmd.extend((0..backslashes).map(|_| u16::from(b'\\')));
        cmd.push(u16::from(b'"'));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(program: &str, args: &[&str]) -> String {
        String::from_utf16(&command_line(program, args).unwrap()).unwrap()
    }

    #[test]
    fn plain_arguments_are_not_quoted() {
        assert_eq!(line("C:\\a.exe", &["x", "y"]), r#""C:\a.exe" x y"#);
    }

    #[test]
    fn empty_and_spaced_arguments_are_quoted() {
        assert_eq!(
            line("a", &["", "b c", "d\te"]),
            "\"a\" \"\" \"b c\" \"d\te\""
        );
    }

    #[test]
    fn quotes_and_backslashes_are_escaped() {
        // Cases from the standard library's own tests.
        assert_eq!(line("a", &[r#"a"b"#]), r#""a" a\"b"#);
        assert_eq!(line("a", &[r"a\\b"]), r#""a" a\\b"#);
        assert_eq!(line("a", &[r#"a\"b"#]), r#""a" a\\\"b"#);
        assert_eq!(line("a", &[r"a b\"]), r#""a" "a b\\""#);
        assert_eq!(line("a", &[r"\"]), r#""a" \"#);
    }

    #[test]
    fn refusals() {
        assert_eq!(command_line("", &[]), Err(QuoteError::EmptyProgram));
        assert_eq!(command_line("a\"b", &[]), Err(QuoteError::QuoteInProgram));
        assert_eq!(
            command_line("a\0", &[]),
            Err(QuoteError::Nul { argument: None })
        );
        assert_eq!(
            command_line("a", &["ok", "b\0"]),
            Err(QuoteError::Nul { argument: Some(1) })
        );
    }
}
