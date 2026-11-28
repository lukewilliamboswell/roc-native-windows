# roc-native-windows

Build native Windows desktop apps in Roc. [Roc Signals](https://github.com/lukewilliamboswell/roc-signals) manages application state, and a Rust host renders Win32 controls.

The platform targets Windows x64 and ARM64. See the [Windows validation checklist](docs/contributing.adoc#windows-handoff) for the native test coverage and remaining checks.

## Create an app

Install the [Roc nightly for 0.1.0](https://github.com/roc-lang/nightlies/releases/tag/nightly-2026-11-26-890d6c8) as `roc`. From the [platform release](https://github.com/lukewilliamboswell/roc-native-windows/releases), copy the URL of the `windows-VERSION-HASH.tar.zst` CLI bundle and set `$env:WINDOWS_TOOL_URL` to it in PowerShell.

```powershell
roc $env:WINDOWS_TOOL_URL -- init my-app
Set-Location my-app
roc windows.roc -- package --target x64mingw
```

This creates the reading-list starter and writes `dist/my-app-x64mingw.msi`. Build on macOS, Linux, or Windows. Install and run the app on Windows. Use `init --simple my-app` for a single-file counter.

- [Build, test, and package an app](docs/apps.adoc)
- [Look up the Win32 controls](docs/ui.adoc)
- [Run the examples on Windows and contribute](docs/contributing.adoc)
- [Read the manual](https://lukewilliamboswell.github.io/roc-native-windows/) · [PDF](https://lukewilliamboswell.github.io/roc-native-windows/roc-native-windows.pdf)

## Examples

Select a recording to open its example folder. [Run the examples on Windows](docs/contributing.adoc#verify-native-windows).

<table>
  <tr>
    <td width="33%" valign="top">
      <a href="examples/starter/"><img src="docs/images/starter.gif" width="100%" alt="Reading List adds Roc guide and marks it as read"></a><br>
      <a href="examples/starter/"><strong>Reading List</strong></a><br>
      Add a title and mark it read.
    </td>
    <td width="33%" valign="top">
      <a href="examples/counter/"><img src="docs/images/counter.gif" width="100%" alt="Counter increments, decrements, and resets its value"></a><br>
      <a href="examples/counter/"><strong>Counter</strong></a><br>
      Change and reset a local value.
    </td>
    <td width="33%" valign="top">
      <a href="examples/todos/"><img src="docs/images/todos.gif" width="100%" alt="Todos adds two tasks and marks one complete"></a><br>
      <a href="examples/todos/"><strong>Todos</strong></a><br>
      Add and complete tasks.
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top">
      <a href="examples/files/"><img src="docs/images/files.gif" width="100%" alt="Files adjusts scan contrast, moves a comparison divider, and shows the SHA-256 digest"></a><br>
      <a href="examples/files/"><strong>Files</strong></a><br>
      Preview a scan, adjust contrast, and check its SHA-256 digest.
    </td>
    <td width="33%" valign="top">
      <a href="examples/http/"><img src="docs/images/http.gif" width="100%" alt="HTTP fetches a guide and shows the response"></a><br>
      <a href="examples/http/"><strong>HTTP</strong></a><br>
      Fetch a response and inspect its status and body.
    </td>
    <td width="33%" valign="top">
      <a href="examples/workers/"><img src="docs/images/workers.gif" width="100%" alt="Workers edits a stock count and shows the reconciliation result"></a><br>
      <a href="examples/workers/"><strong>Workers</strong></a><br>
      Reconcile stock counts in a background worker.
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top">
      <a href="examples/appearance/"><img src="docs/images/appearance.gif" width="100%" alt="Appearance switches between light and dark mode and the example themes"></a><br>
      <a href="examples/appearance/"><strong>Appearance</strong></a><br>
      Switch mode and theme and watch the window restyle.
    </td>
    <td width="33%" valign="top"></td>
    <td width="33%" valign="top"></td>
  </tr>
</table>

[Report an issue](https://github.com/lukewilliamboswell/roc-native-windows/issues) · [License](LICENSE) · [Third-party notices](THIRD_PARTY_LICENSES.md)
