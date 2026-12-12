# roc-native-windows

Build native Windows desktop apps in Roc. [Roc Signals](https://github.com/lukewilliamboswell/roc-signals) connects application state to pure-Roc Fluent 2 controls, and a Rust host presents the scene through DirectComposition and exposes it to Windows UI Automation.

The platform targets Windows x64 and ARM64. See the [Windows validation checklist](docs/contributing.adoc#windows-handoff) for the native test coverage and remaining checks.

## Create an app

Install [Roc 0.1.0](https://github.com/roc-lang/roc/releases/tag/0.1.0) as `roc` and pin that versioned release for app development (see the [platform release notes](https://github.com/lukewilliamboswell/roc-native-windows/releases) for the verified compiler version). Copy the URL of the release's `windows-VERSION-HASH.tar.zst` CLI bundle and set `$env:WINDOWS_TOOL_URL` to it in PowerShell.

```powershell
roc $env:WINDOWS_TOOL_URL -- init my-app
Set-Location my-app
roc windows.roc -- package --target x64mingw
```

This creates the reading-list starter and writes `dist/my-app-x64mingw.msi`. Build on macOS, Linux, or Windows. Install and run the app on Windows. Use `init --simple my-app` for a single-file counter.

- [Build, test, and package an app](docs/apps.adoc)
- [Capability-oriented security and grants](docs/security.adoc)
- [Fluent 2 controls and Canvas reference](docs/ui.adoc)
- Topic guides: [Shells and grids](docs/guide-shells-and-grids.adoc) · [Forms and formatting](docs/guide-forms-and-formatting.adoc) · [Graphics, charts, and maps](docs/guide-graphics-charts-maps.adoc) · [Visual reviews and reports](docs/visual-reviews.adoc) · [Desktop integration](docs/guide-desktop-integration.adoc)
- [Run the examples on Windows and contribute](docs/contributing.adoc)
- [Read the manual](https://lukewilliamboswell.github.io/roc-native-windows/) · [PDF](https://lukewilliamboswell.github.io/roc-native-windows/roc-native-windows.pdf)

## Examples

Select a preview to open its example folder. [Run the examples on Windows](docs/contributing.adoc#verify-native-windows).

<table>
  <tr>
    <td width="33%" valign="top">
      <a href="examples/starter/"><img src="docs/images/starter.gif" width="100%" alt="Reading List adds Roc guide and marks it as read"></a><br>
      <a href="examples/starter/"><strong>Reading List</strong></a><br>
      Add a title and mark it read.
    </td>
    <td width="33%" valign="top">
      <a href="examples/fluent/"><img src="docs/images/fluent.gif" width="100%" alt="Fluent 2 Gallery showcases all controls, themes, and light and dark modes"></a><br>
      <a href="examples/fluent/"><strong>Fluent 2 Gallery</strong></a><br>
      WinUI 3-style reference of every control, token, and curated theme.
    </td>
    <td width="33%" valign="top">
      <a href="examples/graphics/"><img src="docs/images/graphics.gif" width="100%" alt="Graphics pans a 12,000-sample time series, selects a node graph stage, and filters a region map"></a><br>
      <a href="examples/graphics/"><strong>Graphics</strong></a><br>
      Retained vector canvases: time series, node graph, and region map.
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
      <a href="examples/appearance/"><img src="docs/images/appearance.gif" width="100%" alt="Appearance switches between light and dark mode and the example themes"></a><br>
      <a href="examples/appearance/"><strong>Appearance</strong></a><br>
      Switch mode and theme and watch the window restyle.
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top">
      <a href="examples/operating-review/"><img src="docs/images/operating-review.png" width="100%" alt="Trace a freight overrun from the forecast to operating profit."></a><br>
      <a href="examples/operating-review/"><strong>Operating Review</strong></a><br>
      Trace a freight overrun from the forecast to operating profit.
    </td>
    <td width="33%" valign="top">
      <a href="examples/portfolio-review/"><img src="docs/images/portfolio-review.png" width="100%" alt="Follow 3,100 parcels through two depots and inspect a selected route."></a><br>
      <a href="examples/portfolio-review/"><strong>Portfolio Review</strong></a><br>
      Follow 3,100 parcels through two depots and inspect a selected route.
    </td>
    <td width="33%" valign="top">
      <a href="examples/service-operations/"><img src="docs/images/service-operations.png" width="100%" alt="Trace a stock recount and the hand-off to dispatch."></a><br>
      <a href="examples/service-operations/"><strong>Service Operations</strong></a><br>
      Trace a stock recount and the hand-off to dispatch.
    </td>
  </tr>
</table>

Run `blueprint run example -- NAME` in the checkout to try these apps.

| Name | What to try |
| --- | --- |
| [database-browser](examples/database-browser/) | Explore a 50,000-row sample, cancel a query and export a page of results. |
| [shaders](examples/shaders/) | Move the pointer through a field of lights, adjust a raymarched surface and compare frame rates. |
| [system-monitor](examples/system-monitor/) | Chart CPU and memory use, then sort running programs by resource use. |
| [terminal-workspace](examples/terminal-workspace/) | Run interactive shells in tabs, resize the console and interrupt a running command. |
| [music-player](examples/music-player/) | Watch the Aurora shader respond to a bundled song or a local album, then synthesize a tone. |
| [device-configurator](examples/device-configurator/) | Try a virtual echo device, inspect reports and compare ASCII with hex. |
| [video-player](examples/video-player/) | Seek or step through a timecoded clip, switch aspect fit and open a local video. |
| [clipboard-history](examples/clipboard-history/) | Search copied items and keep the app in the notification area. |
| [counter](examples/counter/) | Connect buttons and keyboard input to one piece of state. |
| [tcp](examples/tcp/) | Inspect a streamed response over TLS. |

## Architecture

`roc-native-windows` splits UI into three testable layers: pure Roc Fluent 2 controls built from eight primitives, a portable Rust scene and accessibility engine, and a native Windows host presenting the scene through DirectComposition with Windows UI Automation and Mica/Acrylic backdrops. See the [architecture guide](docs/architecture.adoc) for the full design.

```mermaid
flowchart LR
    app["Roc App"] --> roc["Fluent 2 UI in Roc\n(roc-signals)"]
    roc -->|"Incremental wire stream"| scene["Pure Rust Scene Core\ntaffy · parley · vello_cpu"]
    scene --> win["Windows Host\nDirectComposition · windows-rs"]
    scene --> a11y["Accessibility\nAccessKit · UI Automation"]
    win -.->|"Events & input"| roc
```

### Built on the Rust GUI & Open-Source Ecosystem

This platform builds on these open-source crates and communities:

- **[Linebender](https://github.com/linebender)** ([`vello_cpu`](https://github.com/linebender/vello), [`parley` & `fontique`](https://github.com/linebender/parley), [`kurbo`](https://github.com/linebender/kurbo), [`peniko`](https://github.com/linebender/peniko)) — 2D vector and retained canvas rasterization, geometry, brushes, font fallback, and rich text layout.
- **[Dioxus Labs](https://github.com/DioxusLabs)** ([`taffy`](https://github.com/DioxusLabs/taffy)) — Flexbox and CSS Grid layout engine.
- **[AccessKit](https://github.com/AccessKit/accesskit)** (`accesskit`, `accesskit_windows`) — cross-platform accessibility tree model and native Windows UI Automation provider.
- **[Google Fonts / Fontations](https://github.com/googlefonts/fontations)** (`skrifa`, `read-fonts`) & **[HarfRust](https://github.com/harfbuzz/harfrust)** (`harfrust`, via `parley`) — pure-Rust OpenType shaping and font parsing.
- **[Microsoft `windows-rs`](https://github.com/microsoft/windows-rs)** (`windows`, `windows-sys`) — Win32, DirectComposition, Direct3D 11, DXGI, DWM, WIC, and OLE bindings.
- **[Roc](https://github.com/roc-lang/roc)** & **[`roc-signals`](https://github.com/lukewilliamboswell/roc-signals)** — pure functional language, platform architecture, and fine-grained reactive signal runtime.
- **[Informal Systems](https://github.com/informalsystems)** ([`quint`](https://github.com/quint-co/quint)) & **[Apalache](https://github.com/apalache-mc/apalache)** — formal specification and model checking of host concurrency, input, overlay, canvas, and collections invariants (see [`models/`](models/)).

[Report an issue](https://github.com/lukewilliamboswell/roc-native-windows/issues) · [License](LICENSE) · [Third-party notices](THIRD_PARTY_LICENSES.md)
