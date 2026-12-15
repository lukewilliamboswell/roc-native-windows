# Fluent 2 Gallery

Run `roc run windows dev` from this directory on Windows. Explore eight
categories of controls with the same theme, backdrop and density. Press
**Ctrl+K** to jump to a category or choose a theme. **Ctrl+I** opens the
Theme Inspector.

![Fluent gallery moving between themes and control samples](../../docs/images/fluent.gif)

## Try a different appearance

1. Open **Appearance**. Choose **Library** and **Dark** in the toolbar.
   On a narrow window, expand **Theme settings** to find these controls.
2. Turn on **Custom accent** and drag **Accent hue**. Try **Ambient Glow**
   as the backdrop. Turn off **Custom palette** to use Windows surface colors.
3. Click **Save**, then change the palette and open **Tokens & Themes** to
   compare the same controls at three densities. Return to **Appearance**
   and click **Revert** to recover the saved settings.

![Library in dark mode with accent, frame and sizing controls](../../docs/images/fluent-appearance.png)

**Save** keeps one snapshot of appearance and window limits for this session.
**Reset** restores gallery defaults. The controls under **Live preview** and
**Sample pages** keep their own state. For example, **Sync themes** shows a
progress ring without contacting a service.

## Check resizing

Choose **Compact 480×360..800×600** under **Window size**. Drag an edge to
try the limits, then maximize and restore. The limits apply again on restore.
Choose **Unbounded** to expand the gallery. Windows 11 supports the custom
border colors and corner styles.

Run `roc run windows test --target x64mingw` from this directory
to check the gallery, including [appearance changes](tests/specs/appearance.scm),
[preview controls](tests/specs/appearance-preview.scm) and
[responsive sizing](tests/specs/window-bounds.scm).
