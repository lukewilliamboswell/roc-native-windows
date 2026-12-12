# roc-native-windows

Build desktop apps for Windows x64 and ARM64 in Roc. [Roc Signals](https://github.com/lukewilliamboswell/roc-signals) keeps Fluent 2 controls in sync with your app’s state. The Windows host draws each window and exposes the controls to screen readers through UI Automation.

## Create a Reading List app

You can build the installer on Windows, macOS or Linux. Install [Roc 0.1.0](https://github.com/roc-lang/roc/releases/tag/0.1.0) as `roc`. On the [platform releases page](https://github.com/lukewilliamboswell/roc-native-windows/releases), copy the link to the CLI bundle whose name starts with `windows-` and ends in `.tar.zst`.

Run these commands in PowerShell. Paste the link when prompted.

```powershell
$tool = Read-Host 'Windows CLI bundle URL'
roc $tool -- init my-app
Set-Location my-app
roc windows.roc -- package --target x64mingw --profile size
```

The `size` profile avoids a compiler crash that can occur with the 0.4.0 CLI’s default build.

On Windows x64, open `dist/my-app-x64mingw.msi`, launch the app and add a title. To build for Windows ARM64, use `--target arm64mingw`. For a single-file counter, start with `roc $tool -- init --simple my-app`.

The [online manual](https://lukewilliamboswell.github.io/roc-native-windows/) and [PDF](https://lukewilliamboswell.github.io/roc-native-windows/roc-native-windows.pdf) follow the main branch. The guides below describe this checkout. See [unreleased changes](docs/releases/unreleased.adoc) for features added since the last release.

| Task | Guide |
| --- | --- |
| Develop and ship an app | [Build, test and package](docs/apps.adoc) · [Choose grants](docs/security.adoc) |
| Design a window | [Fluent 2 controls](docs/ui.adoc) · [Shells and grids](docs/guide-shells-and-grids.adoc) · [Forms and formatting](docs/guide-forms-and-formatting.adoc) |
| Explain data | [Graphics, charts and maps](docs/guide-graphics-charts-maps.adoc) · [Link a chart to a row](docs/chart-activation.adoc) · [Save a report](docs/visual-reviews.adoc) |
| Work with Windows | [Desktop integration](docs/guide-desktop-integration.adoc) · [Accessibility](docs/accessibility.adoc) |
| Check behavior and performance | [Write a scenario](docs/spec-runner.adoc) · [Diagnose slow frames](docs/observatory.adoc) · [Measure executable size](docs/visualization-cost.adoc) |

## Examples

To try an example on Windows, follow the [checkout setup](docs/contributing.adoc#verify-native-windows) and run `blueprint run example -- starter` from the repository root. Replace `starter` with another example’s folder name. Select a preview to open its source.

<table>
  <tr>
    <td width="33%" valign="top">
      <a href="examples/starter/"><img src="docs/images/starter.gif" width="100%" alt="Reading List adds Roc guide and marks it as read"></a><br>
      <a href="examples/starter/"><strong>Reading List</strong></a><br>
      Add a title and mark it read.
    </td>
    <td width="33%" valign="top">
      <a href="examples/fluent/"><img src="docs/images/fluent.gif" width="100%" alt="Fluent 2 Gallery switches between controls and themes"></a><br>
      <a href="examples/fluent/"><strong>Fluent 2 Gallery</strong></a><br>
      Try Fluent 2 controls and compare theme tokens.
    </td>
    <td width="33%" valign="top">
      <a href="examples/graphics/"><img src="docs/images/graphics.gif" width="100%" alt="Graphics pans a 12,000-sample time series, selects a node graph stage, and filters a region map"></a><br>
      <a href="examples/graphics/"><strong>Graphics</strong></a><br>
      Pan a time series, select a graph node and filter a map.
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
      Compare themes in light and dark mode.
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

| Name | What to try |
| --- | --- |
| [database-browser](examples/database-browser/) | Explore a 50,000-row sample, cancel a query and export a page of results. |
| [shaders](examples/shaders/) | Move the pointer through a field of lights, adjust a raymarched surface and compare frame rates. |
| [system-monitor](examples/system-monitor/) | Chart CPU and memory use, then sort running programs by resource use. |
| [terminal-workspace](examples/terminal-workspace/) | Run interactive shells in tabs, resize the console and interrupt a running command. |
| [media-player](examples/media-player/) | Play a song with Aurora’s animated visualizer, then switch to a video in the same queue. |
| [device-configurator](examples/device-configurator/) | Try a virtual echo device, inspect reports and compare ASCII with hex. |
| [clipboard-history](examples/clipboard-history/) | Search copied items and keep the app in the notification area. |
| [counter](examples/counter/) | Connect buttons and keyboard input to one piece of state. |
| [tcp](examples/tcp/) | Inspect a streamed response over TLS. |

## Architecture

Roc builds Fluent 2 controls from eight primitives. The Rust scene engine lays out the controls, draws them and builds the accessibility tree. The Windows host presents the scene through DirectComposition and sends input back to Roc. The [architecture guide](docs/architecture.adoc) explains how these layers work together.

```mermaid
flowchart LR
    app["Roc App"] --> roc["Fluent 2 UI in Roc\n(roc-signals)"]
    roc -->|"Incremental wire stream"| scene["Pure Rust Scene Core\ntaffy · parley · vello_cpu"]
    scene --> win["Windows Host\nDirectComposition · windows-rs"]
    scene --> a11y["Accessibility\nAccessKit · UI Automation"]
    win -.->|"Events & input"| roc
```

### Projects behind the platform

| Project | Role |
| --- | --- |
| [Roc](https://github.com/roc-lang/roc) and [Roc Signals](https://github.com/lukewilliamboswell/roc-signals) | App code, controls and reactive state |
| [Dioxus Labs](https://github.com/DioxusLabs) | [Taffy](https://github.com/DioxusLabs/taffy) lays out controls with Flexbox and CSS Grid. |
| [Linebender](https://github.com/linebender) | [Parley and Fontique](https://github.com/linebender/parley) handle text layout and font selection. [Kurbo](https://github.com/linebender/kurbo) and [Peniko](https://github.com/linebender/peniko) describe geometry and brushes. [Vello](https://github.com/linebender/vello) rasterizes the scene with `vello_cpu`. |
| [Fontations](https://github.com/googlefonts/fontations) and [HarfRust](https://github.com/harfbuzz/harfrust) | Parse OpenType fonts and shape text for Parley. |
| [AccessKit](https://github.com/AccessKit/accesskit) | Exposes the accessibility tree through Windows UI Automation. |
| [Microsoft windows-rs](https://github.com/microsoft/windows-rs) | Rust bindings for Win32, DirectComposition, Direct3D 11, DXGI, DWM, WIC and OLE |
| [Quint](https://github.com/quint-co/quint) and [Apalache](https://github.com/apalache-mc/apalache) | Check [models](models/) of concurrency, input, overlays, canvases and collections. |

See the [Windows validation checklist](docs/contributing.adoc#windows-handoff) for test coverage and outstanding checks.

[Report an issue](https://github.com/lukewilliamboswell/roc-native-windows/issues) · [License](LICENSE) · [Third-party notices](THIRD_PARTY_LICENSES.md)
