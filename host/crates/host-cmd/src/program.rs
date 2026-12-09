//! Which programs the platform launches directly: the batch-file rule.
//!
//! `CreateProcessW` runs a file whose name ends in `.bat` or `.cmd` through
//! `cmd.exe`, without being asked. `cmd.exe` splits and expands its command
//! line by rules of its own, so an argument quoted for the C runtime can be
//! read as a command (the 2024 "BatBadBut" class: CVE-2024-24576 in Rust,
//! CVE-2024-27980 and CVE-2024-36138 in Node.js, CVE-2024-1874 in PHP, the
//! umbrella CVE-2024-3566). Windows also drops trailing dots and spaces from a
//! file name, so `run.bat.`, `run.bat ` and `run.bat. .` are batch files too
//! (CVE-2024-43402, the incomplete first fix in Rust).
//!
//! The platform promises that arguments reach the child exactly as given.
//! Through `cmd.exe` that promise cannot be kept, only approximated, so the
//! platform refuses to launch a batch file directly. See
//! `docs/architecture.adoc#security-cmd`.

/// Why a program was refused before anything was started.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ProgramRefusal {
    /// The file would run through `cmd.exe`: its name, with trailing dots and
    /// spaces removed as Windows removes them, ends in `.bat` or `.cmd`.
    BatchFile,
    /// The file name holds a `:`, which names an alternate data stream. No
    /// ordinary file name can hold one, and a stream's own name could hide
    /// the extension Windows acts on.
    StreamName,
    /// The path has no file name.
    NoFileName,
}

/// Checks the program the shell is about to pass to `CreateProcessW` as
/// `lpApplicationName`.
///
/// The shell calls this on the path it will launch, after it has searched
/// the app's startup `PATH` and resolved the path with `GetFullPathNameW`,
/// so `.` and `..` are gone and the name checked is the name Windows acts
/// on. The check strips trailing dots and spaces itself as well, so a path
/// that skipped resolution is still judged by the name Windows would use;
/// for a `\\?\` path, where Windows keeps them, that refuses more, not less.
pub fn check_program(resolved: &str) -> Result<(), ProgramRefusal> {
    let name = file_name(resolved);
    if name.contains(':') {
        return Err(ProgramRefusal::StreamName);
    }
    let effective = name.trim_end_matches(['.', ' ']);
    if effective.is_empty() {
        return Err(ProgramRefusal::NoFileName);
    }
    if is_batch_name(effective) {
        return Err(ProgramRefusal::BatchFile);
    }
    Ok(())
}

/// The name to search the app's startup `PATH` for, given the name the app
/// wrote.
///
/// A name with no extension gets `.exe`, as `CreateProcessW` would add, and
/// only `.exe`. `PATHEXT` is never consulted: it lists `.bat` and `.cmd`, so
/// a search through it could turn `Cmd.new("tool")` into a batch file that
/// shadows the tool. A name that already has an extension is searched as
/// written.
pub fn search_name(name: &str) -> String {
    let file = file_name(name);
    if file.contains('.') {
        name.to_owned()
    } else {
        format!("{name}.exe")
    }
}

/// The last component of a path, after any drive prefix at the start of a
/// path with no directory separator (such as `C:tool.exe`).
fn file_name(path: &str) -> &str {
    match path.rsplit_once(['\\', '/']) {
        Some((_, after_separator)) => after_separator,
        None => strip_drive(path),
    }
}

/// Removes a leading drive specifier (`C:`), which is part of a path and
/// not of the file name.
fn strip_drive(component: &str) -> &str {
    let bytes = component.as_bytes();
    if bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
        &component[2..]
    } else {
        component
    }
}

fn is_batch_name(name: &str) -> bool {
    let bytes = name.as_bytes();
    let Some(start) = bytes.len().checked_sub(4) else {
        return false;
    };
    let ext = &bytes[start..];
    ext.eq_ignore_ascii_case(b".bat") || ext.eq_ignore_ascii_case(b".cmd")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn executables_are_launched() {
        for ok in [
            r"C:\Windows\System32\whoami.exe",
            r"C:\tools\tool",
            r"C:\tools\run.com",
            r"\\?\C:\tools\a b\tool.exe",
            r"C:\x.bat\tool.exe",
            r"C:\tools\notbat",
            r"C:\tools\x.batch",
            r"C:\tools\x.cmdx",
            "relative/tool.exe",
            "C:tool.exe",
        ] {
            assert_eq!(check_program(ok), Ok(()), "{ok}");
        }
    }

    #[test]
    fn batch_files_are_refused_in_every_spelling() {
        for bad in [
            r"C:\s\run.bat",
            r"C:\s\run.cmd",
            r"C:\s\RUN.BAT",
            r"C:\s\run.Cmd",
            r"C:\s\run.bat.",
            r"C:\s\run.bat ",
            r"C:\s\run.bat. .",
            r"C:\s\run.cmd . . ",
            r"\\?\C:\s\run.bat",
            r"\\?\C:\s\run.bat.",
            "C:/s/run.bat",
            "C:run.bat",
            "run.bat",
            ".bat",
        ] {
            assert_eq!(
                check_program(bad),
                Err(ProgramRefusal::BatchFile),
                "{bad:?}"
            );
        }
    }

    #[test]
    fn stream_names_and_empty_names_are_refused() {
        assert_eq!(
            check_program(r"C:\s\run.txt:hidden.bat"),
            Err(ProgramRefusal::StreamName)
        );
        assert_eq!(
            check_program(r"C:\dir\a:hidden.exe"),
            Err(ProgramRefusal::StreamName)
        );
        assert_eq!(
            check_program(r"C:\dir\a:hidden.bat"),
            Err(ProgramRefusal::StreamName)
        );
        assert_eq!(
            check_program("C:/dir/a:hidden.exe"),
            Err(ProgramRefusal::StreamName)
        );
        assert_eq!(
            check_program("C:a:hidden.exe"),
            Err(ProgramRefusal::StreamName)
        );
        assert_eq!(
            check_program(r"C:\s\tool.exe::$DATA"),
            Err(ProgramRefusal::StreamName)
        );
        assert_eq!(check_program("C:"), Err(ProgramRefusal::NoFileName));
        assert_eq!(check_program(r"C:\s\"), Err(ProgramRefusal::NoFileName));
        assert_eq!(check_program(r"C:\s\. ."), Err(ProgramRefusal::NoFileName));
        assert_eq!(check_program(""), Err(ProgramRefusal::NoFileName));
    }

    #[test]
    fn search_adds_only_exe() {
        assert_eq!(search_name("git"), "git.exe");
        assert_eq!(search_name(r"C:\a.b\tool"), r"C:\a.b\tool.exe");
        assert_eq!(search_name("git.exe"), "git.exe");
        assert_eq!(search_name("run.bat"), "run.bat");
    }
}
