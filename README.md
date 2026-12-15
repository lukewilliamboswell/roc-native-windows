# roc-native-windows

Build desktop apps for Windows x64 and ARM64 in Roc. [Roc Signals](https://github.com/lukewilliamboswell/roc-signals) keeps Fluent 2 controls in sync with your app’s state. The Windows host draws each window and exposes the controls to screen readers through UI Automation.

## Install the Windows tool

These instructions cover the next release. For 0.4.0, follow its [published instructions](https://github.com/lukewilliamboswell/roc-native-windows/releases/tag/0.4.0).

Install [Roc 0.1.0](https://github.com/roc-lang/roc/releases/tag/0.1.0) on Windows, macOS or Linux. From the [platform release](https://github.com/lukewilliamboswell/roc-native-windows/releases), copy the full URL of the `windows-VERSION-HASH.tar.zst` bundle. Paste it at the PowerShell prompt below.

```powershell
roc install windows (Read-Host 'Windows CLI bundle URL')
roc run windows init my-app
Set-Location my-app
roc run windows test --check
roc run windows package --target x64mingw --profile size
```

`init` creates Aurora, a media player with music, videos and a sync test. You can check the project and build its installer on all three systems. Use `--target arm64mingw` to package for Windows on Arm.

On Windows x64, open `dist/my-app-x64mingw.msi` to install Aurora. To edit the app on Windows, run `roc run windows dev` in `my-app` and press Ctrl+R in the app after each change. Run `roc run windows test` for native scenarios.

For a smaller project, run `roc run windows init --simple my-counter` in the parent directory.

To try another release alongside your existing one, install its CLI under a new name such as `windows_next`. Installing a tool leaves existing apps pinned to their platform in `src/main.roc`. Follow the [upgrade guide](docs/apps.adoc#upgrade-cli) to move an app. After switching Roc versions, install the tool for that compiler.

The [online manual](https://lukewilliamboswell.github.io/roc-native-windows/), [PDF](https://lukewilliamboswell.github.io/roc-native-windows/roc-native-windows.pdf) and [searchable API reference](https://lukewilliamboswell.github.io/roc-native-windows/api/) follow the main branch. The guides below describe this checkout. See [unreleased changes](docs/releases/unreleased.adoc) for features added since the last release.

| Task | Guide |
| --- | --- |
| Develop and ship an app | [Build, test and package](docs/apps.adoc) · [Choose grants](docs/security.adoc) |
| Design a window | [Fluent 2 controls](docs/ui.adoc) · [Shells and grids](docs/guide-shells-and-grids.adoc) · [Forms and formatting](docs/guide-forms-and-formatting.adoc) |
| Explain data | [Graphics, charts and maps](docs/guide-graphics-charts-maps.adoc) · [Link a chart to a row](docs/chart-activation.adoc) · [Save a report](docs/visual-reviews.adoc) |
| Work with Windows | [Desktop integration](docs/guide-desktop-integration.adoc) · [Accessibility](docs/accessibility.adoc) |
| Check behavior and performance | [Write a scenario](docs/spec-runner.adoc) · [Diagnose slow frames](docs/observatory.adoc) · [Measure executable size](docs/visualization-cost.adoc) |

## Examples

Download `roc-windows-examples-VERSION.zip` from the [same release](https://github.com/lukewilliamboswell/roc-native-windows/releases) as your CLI. Extract the entire archive. Each app points to the platform built for that release. From the extracted folder on Windows, try the business simulation.

```powershell
Set-Location examples/business-dashboard
roc run windows dev
```

The previews below link to the contributor sources. Running those files from this repository requires [building the platform from source](docs/contributing.adoc#verify-native-windows).

<table>
  <tr>
    <td width="33%" valign="top">
      <a href="examples/media-player/"><img src="docs/images/media-player.png" width="100%" alt="Aurora media player and waveform"></a><br>
      <a href="examples/media-player/"><strong>Aurora</strong></a><br>
      Play audio and video or compare a flash with a beep in Sync test.
    </td>
    <td width="33%" valign="top">
      <a href="examples/fluent/"><img src="docs/images/fluent.gif" width="100%" alt="Fluent 2 Gallery switches between controls and themes"></a><br>
      <a href="examples/fluent/"><strong>Fluent 2 Gallery</strong></a><br>
      Try Fluent 2 controls and tune the theme, density and window frame.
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
      <a href="examples/business-dashboard/"><img src="docs/images/business-dashboard.png" width="100%" alt="Harbourline weekly decisions and cold-chain delivery forecast"></a><br>
      <a href="examples/business-dashboard/"><strong>Harbourline</strong></a><br>
      Run a cold chain for 13 weeks. Balance service, spoilage and profit.
    </td>
  </tr>
</table>

| Name | What to try |
| --- | --- |
| [database-browser](examples/database-browser/) | Explore a 50,000-row sample, cancel a query and export a page of results. |
| [shaders](examples/shaders/) | Adjust a raymarched surface and compare display sync with uncapped rendering. |
| [system-monitor](examples/system-monitor/) | Chart CPU and memory use, then sort running programs by resource use. |
| [terminal-workspace](examples/terminal-workspace/) | Run interactive shells in tabs, resize the console and interrupt a running command. |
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
