# Split pane

A two-pane container with a draggable splitter between the panes. WinUI has no splitter control, so the reference is the **Windows Community Toolkit `GridSplitter`**, which takes its visuals and input from **`SizerBase`** (`components/Sizers`, MIT).
Not in the Figma kit: values are *(Toolkit …)* unless marked *(WinUI)*, *(derived)* or *(Our rule)*. Token names refer to `tokens.json`. Light and Dark use the same token names.

## 1. Anatomy & geometry (DIPs)

```
 Vertical splitter (left | right panes)          Horizontal splitter (top / bottom)
 ┌─────────┬──┬──────────┐                        ┌──────────────────────┐
 │         │  │          │                        │                      │
 │  pane 1 │▐ │  pane 2  │   ▐ = 4 × 24 grip      ├────────▬▬────────────┤  ▬ = 24 × 4 grip
 │         │  │          │                        │                      │
 └─────────┴──┴──────────┘                        └──────────────────────┘
            16 strip = hit target + hover plate
```

| Part | Value |
|---|---|
| Splitter strip (cross-axis thickness) | 16 in the Toolkit sample (`GridSplitterPage.xaml` Width/Height 16). The style's floor is 8 (`MinWidth` / `MinHeight`). **Use 16** *(Our rule: matches the sample; gives a comfortable mouse target)*. |
| Strip length | The full height (vertical splitter) or width (horizontal splitter) of the container |
| Strip padding | 4 on all sides (`SizerBasePadding`) |
| Grip ("thumb") | Vertical splitter: 4 wide × 24 tall (`SizerBaseThumbWidth` / `Height`). Horizontal splitter: 24 × 4. Corner radius 2 (`SizerBaseThumbRadius`), so a full pill. Centred in the strip. |
| Grip visibility | Shown by default (`IsThumbVisible` true); can be hidden |
| Strip corner radius | 0 (none set) |
| Strip fill | See state matrix. At rest it's transparent, so only the grip shows. |
| Divider line | None in the Toolkit. If the panes need a visible boundary, the panes draw their own border (e.g. `stroke.divider.default`) *(Our rule)*. |
| Cursor | `SizeWestEast` (`IDC_SIZEWE`) for a vertical splitter, `SizeNorthSouth` (`IDC_SIZENS`) for a horizontal one, over the whole strip; overridable (`SizerBase.Properties.cs`). Keep it during a drag even if the pointer leaves the strip *(Our rule: capture)*. |
| Focus visual | Standard 2 + 1 ring (`stroke.focus.*`) around the strip (`UseSystemFocusVisuals`) |

## 2. State matrix

| State | Strip fill | Grip |
|---|---|---|
| Rest | `controlAlt.transparent` | `controlStrong.default` |
| Hover | `controlAlt.tertiary` | `controlStrong.default` |
| Pointer down, not yet moved | `controlAlt.tertiary` (the Toolkit shows PointerOver on press) | `controlStrong.default` |
| Dragging | `controlAlt.quaternary` | `controlStrong.default` |
| Disabled | `controlAlt.disabled` | `controlStrong.default` at 45 % opacity |

Focus: the standard ring, keyboard focus only. It combines with any state.

Transitions: the strip fill changes over 83 ms (`BrushTransition` 0.083 s = `motion.duration_ms.controlFaster`). The grip never animates. Snap under reduced motion.

Dragging → rest: on release the strip goes to Hover if the pointer is still over it, otherwise to Rest.

## 3. Interaction & keyboard

| Input | Behaviour | Source |
|---|---|---|
| Drag (mouse / pen / touch) | Resize along the splitter's axis only. Movement snaps to `DragIncrement` steps (default 1 DIP, truncated toward zero). Horizontal movement inverts in RTL. | `SizerBase.Events.cs` `OnManipulationDelta`, `SizerBase.Properties.cs` |
| Left / Right (vertical splitter) | Move the splitter by `KeyboardIncrement` = **8 DIP** per key press or repeat. Inverts in RTL. | `OnKeyDown`, default 8 |
| Up / Down (horizontal splitter) | Move by 8 DIP | same |
| Other arrow keys | Ignored (Up/Down on a vertical splitter do nothing) | same |
| Shift / Ctrl + arrow | No larger step in the Toolkit *(unverified anywhere else; we add none)* | — |
| Home / End | *(Our addition)* Move to the first pane's minimum / maximum. Not in the Toolkit. | — |
| Keyboard while a pointer drag is active | Ignored | `OnKeyDown` `_dragging` guard |
| Tab | The splitter is a tab stop (`IsTabStop` true) | `SizerBase.xaml` |
| Escape during a pointer drag | *(Our addition, verify there's demand)* Cancel and restore the size from before the drag | — |
| Double-click | No action in the Toolkit *(Our rule: none)* | — |

Sizing rules (GridSplitter):
- With a fixed-size pane next to a star-sized (proportional) pane, only the fixed pane's size changes; the proportional pane absorbs the rest. With two star-sized panes, both are rewritten as star values that keep their actual sizes (`GridSplitter.Events.cs`).
- Each pane's MinWidth / MaxWidth (MinHeight / MaxHeight) is honoured. A move that would break a limit is refused for that step, and the splitter stops at the limit (`GridSplitter.Helpers.cs`).
- `ResizeBehavior` defaults to `BasedOnAlignment` (the panes either side of the splitter); `ResizeDirection` defaults to `Auto` (from the splitter's shape).

## 4. Accessibility (UIA)

The Toolkit peer (`SizerAutomationPeer`) inherits `FrameworkElementAutomationPeer`, which defaults to ControlType `Custom` with no patterns. Name: the app's AutomationProperties.Name, else the element name, else "Sizer" (`Resources.resw` `WCT_SizerBase_AutomationName`). That gives a screen reader nothing to act on, so we go further:

| Property | Value |
|---|---|
| ControlType | `Thumb` *(Our rule)* |
| Name | The app-supplied label, e.g. "Resize sidebar". Default: "Splitter" *(Our rule)*. |
| Patterns | `RangeValue` *(Our rule)*: Value = first pane's size in DIPs, Minimum / Maximum = the current limits, SmallChange = 8, LargeChange = 8, IsReadOnly false. `SetValue` moves the splitter. Also `Transform` with CanMove = true *(Our rule; WPF's GridSplitter does this, unverified here)*. |
| Orientation | Vertical for a left/right split, Horizontal for a top/bottom split |
| IsKeyboardFocusable / IsEnabled | true / true; false / false when disabled |
| Events | `RangeValue_Value` property-changed at the end of a keyboard step or drag (not on every pointer move) |
| High contrast | Strip fill transparent at rest. Hover fill `highlightText`, pressed fill `highlight`, disabled fill `window`. Grip `buttonText`. Focus: outer `windowText`, inner `window`. *(Toolkit HC dictionary; note that hover deliberately inverts to the highlight-text colour.)* |

## 5. Edge cases

- **Container too small for both minimums:** give the first pane its minimum and clip the second *(Our rule)*. Don't let the splitter leave the container.
- **Window resize:** keep the first pane's size in DIPs if the user has dragged it, otherwise keep the initial proportion *(Our rule; the host already tracks `user_adjusted`)*.
- **DPI change:** sizes are in DIPs; re-snap the strip to whole device pixels.
- **Collapsed pane:** hide the splitter too and give the other pane the full size *(Our rule)*.
- **Current host differs:** `host/src/controls/split_pane.rs` draws a 1-px hairline at rest in a 6-DIP hit target, with an accent highlight and 16-DIP keyboard steps. This spec changes it to a 16-DIP strip, a transparent rest state with a 4 × 24 grip, and 8-DIP steps; keep Home/End.
- **WinUI SplitView** is a show/hide navigation pane (open pane 320, compact 48: `SplitViewOpenPaneThemeLength`, `SplitViewCompactPaneThemeLength`), not user-resizable. Don't use it as a model.
- **Reference:** Windows Community Toolkit Gallery → Sizers → GridSplitter.

Sources (CommunityToolkit/Windows, MIT): `components/Sizers/src/SizerBase.xaml`, `SizerBase.Events.cs`, `SizerBase.Properties.cs`, `SizerAutomationPeer.cs`, `GridSplitter/GridSplitter.Events.cs`, `GridSplitter/GridSplitter.Helpers.cs`, `GridSplitter/GridSplitter.Data.cs`, `Strings/en-US/Resources.resw`, `components/Sizers/samples/GridSplitterPage.xaml`. (microsoft-ui-xaml, MIT): `dxaml/xcp/dxaml/themes/generic.xaml` (SplitView lengths), `controls/dev/CommonStyles/Common_themeresources_any.xaml` (`ControlAltFillColor*`, `ControlStrongFillColorDefault` → our keys).
