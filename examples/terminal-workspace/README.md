# Terminal Workspace

From the repository root, run `blueprint run example -- terminal-workspace`.
The app opens PowerShell 7 if `pwsh.exe` is on PATH and falls back to Windows
PowerShell. Choose **Command Prompt** or **WSL** in the profile picker, then
select **New tab**. WSL needs a local installation and a default distribution.
The app tries the selected executable only when you open a tab.

**This example runs real commands as your Windows user.** Every dependency
has the same authority through `Grants.pty`. Check the clipboard before
pasting. A newline sends Enter and may execute a command immediately.

## Try it

1. Run `Get-ChildItem`. Try Tab completion and the Up and Down arrows. Start
   `ping -t 127.0.0.1` and interrupt it with Ctrl+C.
2. Run `$Host.UI.RawUI.WindowSize`. Drag the divider or window edge and run
   it again. Check the width and height against the status bar.
3. Ctrl+Shift+C copies the visible screen. Ctrl+Shift+V sends up to 64 KiB
   of UTF-8 text to the shell. Try pasting two commands. Open a second tab
   and switch back while the first command is running.
4. Run `1..5000 | ForEach-Object { "line $_" }`. Switch tabs during output.
   **End session** stops the shell and keeps the final screen. **Close tab**
   removes it. Check Task Manager after closing the window to confirm the
   shells and console hosts exit.

## How it works

`src/main.roc` starts each shell in a worker. The streaming job owns the
session and drains output before waiting for the exit code. A second job
moves the control handle back and forth to send input, resize or kill the
session. The page keeps a bounded queue of pending writes per tab. Closing a
tab removes its worker subscriptions. Switching tabs keeps them mounted.

`logic/VtGrid.roc` carries partial UTF-8 and escape sequences across reads.
It handles common cursor, erase and color commands. `src/Screen.roc` draws
the visible grid on a Canvas. The example uses one cell per Unicode scalar,
US keyboard mappings and a maximum of 320 columns by 120 rows. It omits
scrollback, alternate screens, IME composition and full terminal emulation.

## Tests

From this directory run `roc ../../cli/windows.roc -- test --target x64mingw`.
The Windows spec uses a deterministic line editor. It echoes input, prints
dimensions on resize and recognizes `echo`, `cls`, Ctrl+C and `exit`. It
never runs a process. The host tests in `host/src/effects/cmd/tests/pty.rs`
exercise real consoles. The roc-star target in `tests/star/correctness.roc`
checks arbitrary byte boundaries and the screen bounds after resizing.
