# roc-native-windows

Build native Windows desktop apps in Roc. [Roc Signals](https://github.com/lukewilliamboswell/roc-signals) manages application state, and a Rust host renders Win32 controls.

The platform targets Windows x64 and ARM64. See the [Windows validation checklist](docs/contributing.adoc#windows-handoff) for the native test coverage and remaining checks.

## Create an app

Install the Roc nightly linked in the [platform release notes](https://github.com/lukewilliamboswell/roc-native-windows/releases) as `roc`. Copy the URL of the release's `windows-VERSION-HASH.tar.zst` CLI bundle and set `$env:WINDOWS_TOOL_URL` to it in PowerShell.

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

More examples in [`examples/`](examples/): [**Graphics**](examples/graphics/) (retained vector canvases with a 12,000-sample time series, clickable node graph, and region map), [**Variants**](examples/variants/), [**Programs**](examples/programs/), and [**TCP**](examples/tcp/).

## Architecture

`roc-native-windows` splits UI into three testable layers: pure Roc Fluent 2 controls built from eight primitives, a Win32-free Rust scene and accessibility core, and a thin single-surface Windows host shell with zero per-control child HWNDs. See the [architecture guide](docs/architecture.adoc) for the full design.

```mermaid
flowchart TB
    app["Roc App"]

    subgraph platform_roc["Platform Layer (Pure Roc)"]
        ui["Ui Public API"]
        fluent["`FluentTokens + 6 Fluent* control modules
Controls, Layout, Overlays, Pickers, Collections, DataGrid`"]
        prim["`Primitive layer
prim-box, prim-text, prim-shape, prim-scroll,
prim-text-edit, prim-image, prim-canvas, prim-layer`"]
        ui --> fluent --> prim
    end

    signals["`roc-signals
Fine-grained reactive graph & incremental binary command stream`"]

    subgraph rust_core["Pure Rust Scene & Accessibility Core (Zero Win32 Dependencies)"]
        scene["`host-scene
Retained scene tree, input, IME, transitions & vector canvases`"]
        taffy["`taffy
Flexbox & CSS Grid layout`"]
        text["`parley + fontique + harfrust / skrifa
Text layout, font fallback & OpenType shaping`"]
        render["`vello_cpu + kurbo + peniko
2D vector & retained canvas rasterization`"]
        a11y["`host-a11y + accesskit
Accessible tree & text/canvas bridges`"]
        scene --> taffy
        scene --> text
        taffy --> render
        text --> render
        text --> a11y
        scene --> a11y
    end

    subgraph win_shell["Thin Windows Host Shell (host — Single-Surface DirectComposition, Zero Child HWNDs)"]
        winrs["`windows-rs / windows-sys
DirectComposition, D3D11/DXGI premultiplied swapchains,
DWM Mica/Acrylic/frame, WIC, OLE drag-and-drop, dynamic icu.dll`"]
        uia["`accesskit_windows
Native Windows UI Automation provider`"]
    end

    app --> ui
    app --> signals
    prim --> signals
    signals -->|"Incremental binary command stream"| scene
    render --> winrs
    a11y --> uia
    winrs -.->|"Input, IME & system facts"| signals
    uia -.->|"UI Automation actions"| scene
```

### Built on the Rust GUI & Open-Source Ecosystem

This platform stands on the shoulders of generous open-source communities and crates:

- **[Linebender](https://github.com/linebender)** ([`vello_cpu`](https://github.com/linebender/vello), [`parley` & `fontique`](https://github.com/linebender/parley), [`kurbo`](https://github.com/linebender/kurbo), [`peniko`](https://github.com/linebender/peniko)) — 2D vector and retained canvas rasterization, geometry, brushes, font fallback, and rich text layout.
- **[Dioxus Labs](https://github.com/DioxusLabs)** ([`taffy`](https://github.com/DioxusLabs/taffy)) — Flexbox and CSS Grid layout engine.
- **[AccessKit](https://github.com/AccessKit/accesskit)** (`accesskit`, `accesskit_windows`) — cross-platform accessibility tree model and native Windows UI Automation provider.
- **[Google Fonts / Fontations](https://github.com/googlefonts/fontations)** (`skrifa`, `read-fonts`) & **[HarfRust](https://github.com/harfbuzz/harfrust)** (`harfrust`, via `parley`) — pure-Rust OpenType shaping and font parsing.
- **[Microsoft `windows-rs`](https://github.com/microsoft/windows-rs)** (`windows`, `windows-sys`) — Win32, DirectComposition, Direct3D 11, DXGI, DWM, WIC, and OLE bindings.
- **[Roc](https://github.com/roc-lang/roc)** & **[`roc-signals`](https://github.com/lukewilliamboswell/roc-signals)** — pure functional language, platform architecture, and fine-grained reactive signal runtime.
- **[Informal Systems](https://github.com/informalsystems)** ([`quint`](https://github.com/quint-co/quint)) & **[Apalache](https://github.com/apalache-mc/apalache)** — formal specification and model checking of host concurrency, input, overlay, canvas, and collections invariants (see [`models/`](models/)).

[Report an issue](https://github.com/lukewilliamboswell/roc-native-windows/issues) · [License](LICENSE) · [Third-party notices](THIRD_PARTY_LICENSES.md)
