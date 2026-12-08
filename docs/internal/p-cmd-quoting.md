# P: command-line quoting and batch files

Status: decided in the Stage 2 preparation shard, 2026-12-08. Code:
`host/crates/host-cmd` (`quote.rs`, `program.rs`). Nothing here starts a
process.

## What the platform promises

An app with the `Cmd` grant may run any program with any arguments (D16).
The one thing the platform owes it is that **arguments reach the child
exactly as given**. Quoting is the platform's job, not the author's.

## Ordinary programs

A Windows process receives one string. Nearly every program splits it with
the Microsoft C runtime's rules (`CommandLineToArgvW` agrees on everything
the quoting writes). `host-cmd::quote` builds that string with the Rust
standard library's audited quoting (`append_arg`, `make_command_line`,
Rust 1.98.1), ported with its MIT/Apache-2.0 notice:

- The program is always quoted. It cannot hold `"` (no Windows file name
  can) and is refused if it does.
- An argument is quoted if it is empty or holds a space or tab. Backslashes
  are doubled only before a `"`, and each inner `"` gets one more.
- A NUL in the program or any argument is refused with its index, never
  truncated.
- No `Raw` escape hatch and no forced quoting; the platform has no use for
  either.

The shell passes the resolved program as `lpApplicationName` too, so the
command line never decides which file runs.

Programs that parse their own command line differently (`cmd.exe`,
`msiexec`, some installers) receive the same string; what they make of it is
theirs. That is part of D16: `Cmd.new("cmd.exe").args(["/c", input])` runs
what `input` says, and the docs warn about untrusted input reaching a
shell.

## Batch files: refused

`CreateProcessW` runs a `.bat` or `.cmd` file through `cmd.exe` without being
asked. `cmd.exe` expands `%VAR%` before it parses quotes, treats `&`, `|`,
`<`, `>`, `^` and `(` `)` as syntax, and (with delayed expansion) `!VAR!`.
An argument quoted for the C runtime can therefore end the quoted string
and run a command. This is the 2024 "BatBadBut" class, disclosed by RyotaK
(Flatt Security):

| Runtime | Identifier | Fix |
|---|---|---|
| Umbrella (CERT/CC VU#123335) | CVE-2024-3566 | Per runtime |
| Rust std | CVE-2024-24576 | 1.77.2: `cmd.exe`-specific escaping, refuse what cannot be escaped |
| Rust std, incomplete fix | CVE-2024-43402 | 1.81.0: names ending in dots or spaces (`run.bat.`, `run.bat. .`) were not detected; Windows drops them, so they still ran as batch files. Detection now uses the name after `GetFullPathNameW` |
| Node.js | CVE-2024-27980 | `spawn` refuses `.bat`/`.cmd` unless `shell: true` |
| Node.js, incomplete fix | CVE-2024-36138 | July 2024 releases closed the bypass |
| PHP | CVE-2024-1874 | `proc_open` escaping |
| Haskell `process` | HSEC-2024-0003 | Escaping |

Go, Python, Ruby and Erlang changed documentation only; Java declined.

Rust's fix escapes for `cmd.exe`: `cmd.exe /e:ON /v:OFF /d /c "..."`, every
argument with a non-allow-listed character quoted, `"` doubled, `%` replaced
by `%%cd:~,%` so no variable expands, `\r`/`\n` refused, and a trailing `\`
forcing quotes. The original researcher calls the `%` trick effective in
testing but is "still unsure" it is the best method.

**Decision: `host-cmd` refuses to launch a batch file directly**
(`ProgramRefusal::BatchFile`, answered as a typed launch error). Reasons:

1. The promise is exactness, not the absence of injection. Rust's escaping
   stops injection, but the script sees its arguments exactly only if it
   reads them as `%~1`. A script that uses `%1`, `%*` or enables delayed
   expansion itself receives quotes, `%%cd:~,%` artefacts or expanded `!`.
   The platform could not say "arguments reach the child exactly" and mean
   it.
2. Some arguments cannot be passed at all (`\r`, `\n`). A refusal of the
   whole launch is clearer than a refusal of certain strings.
3. The plan's three uses do not need it. A packaged tool is an executable;
   a packaged script runs under an interpreter the app names (PowerShell
   with `-NoProfile -ExecutionPolicy Bypass -File <path>`); an installed
   program is an executable. An author who really wants a batch file writes
   `Cmd.new("cmd.exe").args(["/d", "/c", path, ...])` and owns that choice
   under D16. The docs say exactly that.

If the owner prefers breadth here, the alternative is a port of Rust's
`make_bat_command_line` and `append_bat_arg` into `host-cmd` behind the same
check. It is about 120 lines and the tests in `tests/quoting.rs` would gain
a `cmd.exe` reference parser. It changes no API: today's `BatchFile` refusal
would become a launch.

### How a batch file is detected

`check_program` runs on the path the shell is about to launch, after the
`PATH` search and `GetFullPathNameW` (which removes `.` and `..` and the
trailing dots and spaces Windows ignores). It also does its own stripping,
so a path that skipped resolution is judged by the name Windows would act
on:

- Take the last component, after `\` or `/` and any `C:` drive prefix.
- Refuse a `:` in it: an alternate data stream (`a.txt:x.bat`,
  `tool.exe::$DATA`) is never an ordinary program, and its stream name
  could carry the extension Windows acts on.
- Remove trailing `.` and ` ` in any mix (`run.bat. .`), the CVE-2024-43402
  variant.
- Refuse if what remains ends in `.bat` or `.cmd`, ASCII case-insensitive.

For a `\\?\` path Windows keeps trailing dots and spaces; stripping them
anyway refuses more, never less.

### The `PATH` search

`Cmd.new("tool")` searches the app's startup `PATH` for `search_name("tool")`,
which is `tool.exe`. A name with no extension gets `.exe` and nothing else.
`PATHEXT` is never used: it lists `.BAT` and `.CMD`, so a search through it
would let a `tool.bat` earlier on `PATH` shadow `tool.exe`, which is how
BatBadBut reached programs that never named a batch file.

## Tests

- `tests/quoting.rs`: a reference parser written from the documented rules,
  in both the 2008+ C runtime and `CommandLineToArgvW` variants. Property
  tests generate hostile programs and arguments (quotes, backslash runs,
  `cmd.exe` metacharacters, `%`, `!`, control characters, non-ASCII and
  astral text) and check the command line parses back to them under both.
  A NUL is refused with its index. The BatBadBut payloads round-trip
  exactly against an executable.
- `src/program.rs` and `tests/batch.rs`: every spelling of a batch name
  (case, trailing dots and spaces, `\\?\`, `/`, drive-relative) is refused,
  as is a stream name, and the refusal comes before any quoting.

Sources: Flatt Security, "BatBadBut: You can't securely execute commands on
Windows" (2024-04-09); Rust security advisories for CVE-2024-24576
(2024-04-09) and CVE-2024-43402 (2024-09-04); Node.js April and July 2024
security releases; Microsoft Learn, "Parsing C command-line arguments";
Rust std 1.98.1 `sys/args/windows.rs` and `sys/process/windows.rs`.
