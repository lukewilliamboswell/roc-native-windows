# Follow-up issue: a reusable Windows terminal control

Written for the owner to post after issue #3 is replaced. Not posted.

**Title:** Add a reusable Windows terminal control on top of `Win.Cmd`

---

## Goal

Let an app open an interactive shell, REPL or console tool in a native
terminal control. The original issue #3 proposed this. Issue #3 now
covers the process layer it needs, `Win.Cmd`, which runs programs from
worker tasks with exact argument quoting, nested job objects and the
`Win.Features.cmd` grant. This issue holds the interactive part.

The terminal's design draws on these sources:

- the command builder from
  [Basic CLI](https://roc-lang.github.io/basic-cli/0.26.0/Cmd/);
- named program declarations from
  [Roc Ray](https://github.com/lukewilliamboswell/roc-ray/blob/main/platform/Cmd.roc);
- terminal session lifecycle ideas from
  [Roc GUI](https://github.com/lukewilliamboswell/roc-gui/blob/main/platform/Process.roc).

## Shape

- `Win.Ui.terminal(command, props)` takes a `Win.Cmd` command and starts
  one session per mount. Its props are an accessible label, a stop
  signal, and typed status events for starting, running, exited with a
  code, stopped and failed. The final screen stays after exit. Retry by
  mounting a fresh session.
- The session runs under a pseudoconsole (ConPTY), not the pipes `Cmd`
  uses, so the child sees a console. Launch, I/O and teardown use the
  same machinery as `Cmd`: launch by explicit application path, the job
  objects nested inside the app's, an explicit inherited-handle list, and
  waits through the reactor, off the UI thread.
- The grant is `Win.Features.cmd`. With it, the app may run anything, as
  it may with `Cmd`. Without it, no session starts.
- Starting limits: four sessions per app, 64 KiB of queued input per
  session, and 2,000 lines of scrollback.

## Terminal

- [ ] A bounded VT renderer with Unicode, colours, cursor motion, resize,
  scrollback and ordinary shell editing keys.
- [ ] A documented focus-exit shortcut, so Tab stays with the shell.
- [ ] An accessible read-only transcript, with status announced
  separately.
- [ ] Child output treated as display data. Escape sequences that try to
  change the clipboard, open links or act on the host are ignored. Copy
  and Paste stay scoped to the focused terminal and need a user action.

## Example and tests

- [ ] A Terminal example with Start and Stop, a bundled deterministic
  REPL, and an installed `cmd.exe` profile. It shows resize, exit status,
  and a child process launched from the shell. The docs cover safe
  handling of untrusted input passed to a shell.
- [ ] Tests for ConPTY input and resize, fragmented VT output, buffer
  limits, cancellation races, and teardown with a busy pipe or a running
  descendant. Scripted UI specs use simulated sessions. Real integration
  tests use owned fixture programs, as `Cmd`'s do.
- [ ] Native runs pass on x64 and ARM64. An ordinary build, a staged ZIP
  and an MSI installation are tested.
- [ ] Keyboard focus, the accessible transcript, contrast and DPI are
  checked by hand on an interactive Windows desktop, and the results are
  recorded.
