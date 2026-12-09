# Fluent design specs

The reference for how our custom-drawn controls should look and behave on Windows 11. Contributors and agents should read these before changing the Fluent tokens in `platform/FluentTokens.roc`, the six pure-Roc control modules (`platform/FluentControls.roc`, `platform/FluentPickers.roc`, `platform/FluentCollections.roc`, `platform/FluentDataGrid.roc`, `platform/FluentLayout.roc`, `platform/FluentOverlays.roc`), the scene engine in `host/crates/host-scene/`, or its Win32 shell (`SceneHost` and `OverlayBridge`) in `host/src/scene/`, and should write expect checks against the numbers here.

## Files and module map

| Area | Platform module | Spec files |
|---|---|---|
| Tokens | `platform/FluentTokens.roc` | `tokens.json`: colours (Light / Dark / high-contrast map + the four contrast themes), elevation-border gradients, materials, type ramp, radii, strokes, shadows, motion |
| Commands | `platform/FluentControls.roc` | `button.md`, `link.md`, `toolbar.md` |
| Choice | `platform/FluentControls.roc` | `checkbox.md` (incl. tri-state aggregate), `radio-group.md`, `toggle-switch.md`, `combo-box.md` (incl. the non-editable "choice" dropdown and `ListBox`) |
| Input | `platform/FluentControls.roc` | `text-field.md` (incl. multiline `TextArea`), `search-box.md`, `range-slider.md` (incl. single `Slider` rules) |
| Status & disclosure | `platform/FluentControls.roc` | `info-bar.md`, `progress.md` (bar + ring), `badge.md`, `expander.md`, `tabs.md` |
| Pickers | `platform/FluentPickers.roc` | `date-picker.md`, `time-picker.md` |
| Collections | `platform/FluentCollections.roc` | `list-view.md` (report-style columns & virtualised rows), `tree-view.md` |
| Data grid | `platform/FluentDataGrid.roc` | `data-grid.md` (active cell, rectangular selection, in-place editing, TSV paste, column headers) |
| Layout & containers | `platform/FluentLayout.roc` | `split-pane.md`, `scroll-view.md` (plus stacks, wrap, grid, panel and typography) |
| Overlays | `platform/FluentOverlays.roc` | `menu.md` (context menu, menu button, cascading submenus), `flyout.md` (shared popup surface rules), `tooltip.md`, `dialog.md` |

Each control file has the same five sections: anatomy & geometry, state matrix, interaction & keyboard, accessibility (UIA, incl. high contrast), edge cases. Each ends with a Sources line.

## Conventions

- **Units:** DIPs (1 DIP = 1 px at 96 DPI). Scale with the window's DPI. Snap borders to whole device pixels.
- **Colours:** `#RRGGBBAA`, straight (not premultiplied) alpha, sRGB.
- **Token names** in the control files are keys in `tokens.json` without the theme prefix: `control.default` means `color.light["control.default"]` or `color.dark["control.default"]`. `elevationBorder.*`, `shadow.*` and `material.*` work the same way. Light and Dark always share token names, so a control spec never branches on theme. High contrast uses `color.highContrastMap` plus each file's HC table.
- **Name scheme:** WinUI resource names camelCased by layer (`ControlFillColorDefault` → `control.default`, `ControlStrongStrokeColorDefault` → `stroke.controlStrong.default`). `legacy.*` keys are the older `SystemControl*` palette that current WinUI templates still use. `accentOpacity.*` values are the system accent at a fixed opacity, computed at runtime.
- **Geometry** is measured from the outer border box, border included, unless a row says otherwise.
- **Per-control exceptions** to the shared tokens are stated in the control file. For example, slider colours snap instead of using `motion.usage.brushTransition`.

## Sources and precedence

1. **WinUI 3 (`microsoft/microsoft-ui-xaml`, MIT) is authoritative.** Theme resources, control templates, behaviour code and automation peers. We use the default `*_themeresources.xaml` set. The `*_perf2026` variants load only when an app opts in to `DefaultStyleOptimizations` (`controls/dev/dll/XamlControlsResources.cpp`); their values match the default set.
2. **Windows Community Toolkit** (`CommunityToolkit/Windows`, MIT): behaviour for controls WinUI lacks (RangeSelector, GridSplitter / Sizers).
3. **WinUI 3 Gallery** (`microsoft/WinUI-Gallery`, MIT): usage and sample behaviour (e.g. TableView editing keys).
4. **Windows UI kit (Figma Community)**, file `d3ftsPLbYctzxEp4wSXOCR`: secondary. It is used only where WinUI defines nothing (e.g. button min width 120, the compact button size, icon + label layout, Mica colours, blur radii). Where kit and WinUI differ, the spec uses WinUI and may keep a short "Kit: …" note.
5. **Our own decisions**, where Windows has no answer or we deliberately differ, are marked *(Our rule)*, *(Our addition)* or *(Our choice)*. The WinUI behaviour is stated next to them.

Other markers: *(derived)* means computed from template arithmetic. *(verify)* / *(unverified)* means not found in source; check it in WinUI 3 Gallery before writing tests that depend on it.

All repos are cited by path relative to their root (`mux:`, `ctk:`, `gallery:` prefixes in some files). Sources were read at their default-branch heads on 2026-12-08.

## Open items

Not found in source; each is marked where it appears:

- **System animation tables:** tooltip fade, flyout open/close, ContentDialog scale and fade, and the ToggleSwitch knob slide all come from Windows' own animation table (uxtheme / theme animations), not from WinUI XAML. The specs propose values marked as our rule; measure them in Gallery.
- **Lottie-driven visuals:** the CheckBox check path and easing, and ProgressRing's determinate start angle.
- **Small geometry:** focus-ring radius for CheckBox, RadioButton, ToggleSwitch and ListView items; the width of icon-only toolbar buttons; the menu separator width; date/time picker field and CalendarView heights; TreeView row height 32 (derived).
- **Data grid:** editing has no WinUI API yet (TableView preview). F2/Enter/Escape come from the Gallery sample.
- **Rounded alpha:** `accent.secondary` is 0.9 × 255 = 229.5 and is stored as E5.

## Licensing

- WinUI, WinUI Gallery and the Community Toolkit are MIT-licensed. These docs record measured values (colours, sizes, timings, key bindings) and short identifiers, not copied source.
- Figma Community files are published under CC BY 4.0. These docs record measured values, not the kit's artwork, and no kit images are copied here. If we ever commit kit screenshots or exported assets, add an attribution entry for the Windows UI kit to `THIRD_PARTY_LICENSES.md`.
- Segoe UI Variable and Segoe Fluent Icons are Windows system fonts. Reference them by family name and do not redistribute them.
