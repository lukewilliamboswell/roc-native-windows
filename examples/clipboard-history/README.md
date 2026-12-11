# Clipboard History

A Fluent 2 Windows clipboard history manager built with `Grants.clipboard`, `Grants.clipboard_read`, and `Grants.tray`.

## Features

- **Live clipboard watching** via `Clipboard.watch_changes`, automatically skipping entries excluded by Windows privacy formats (`ExcludeClipboardContentFromMonitorProcessing` and `CanIncludeInClipboardHistory = 0`) such as password managers.
- **Text & image capture** via `Clipboard.read_text` (bounded to 1 MiB UTF-8) and `Clipboard.read_image` (decodes `"PNG"`, `CF_DIBV5`, and `CF_DIB` into bounded `Ui.Raster` previews, max 32 MiB).
- **Split-pane Fluent 2 UI** (`Ui.split_pane` + virtualized `Ui.list_view`): search by text/format/source app, filter by `All` / `Text` / `Images`, **Pause / Resume Capture** (disposes and re-registers the native listener), **Pin / Unpin**, **Clear unpinned**, and **Copy** back to the clipboard without creating duplicate loops.
- **System tray support**: minimizes to the Windows notification area while continuing to capture clipboard history.

## Structure

- `logic/History.roc` — pure-Roc bounded history model (deduplication by sequence & content, pinning, search/format filtering, self-copy suppression, and `expect` unit tests).
- `src/main.roc` — Fluent 2 split-pane view, `Clipboard.watch_changes` / `read_text` / `read_image` subscriptions, and tray integration.
- `src/HistoryStyle.roc` — Fluent 2 Mica appearance and layout styles.
- `tests/specs/clipboard-history.scm` — deterministic `--test` spec exercising `(set-clipboard-text ...)` and `(set-clipboard-image ...)`.

## Build, Run, and Test

From the repository root:

```sh
# Run pure-Roc and app expect tests
roc test examples/clipboard-history/logic/History.roc
roc check examples/clipboard-history/src/main.roc
roc test examples/clipboard-history/src/main.roc

# Build and launch on Windows
roc-stable scripts/build.roc -- run clipboard-history
```

From `examples/clipboard-history/`:

```sh
# Validate spec syntax
roc ../../cli/windows.roc -- test --check

# Run deterministic native behavior tests on Windows
roc ../../cli/windows.roc -- test
```

## Manual QA Checklist

1. Launch the app and copy text from Notepad or a browser; confirm the entry appears with source app name and full detail preview.
2. Take a screenshot (`Win+Shift+S`); confirm an `Image` item appears and renders in the right detail pane.
3. Copy a password from a password manager that sets `ExcludeClipboardContentFromMonitorProcessing` or `CanIncludeInClipboardHistory = 0`; confirm nothing is recorded.
4. Pin an item, click **Clear unpinned**, and confirm only pinned items remain.
5. Click **Copy** on a text item and confirm it copies cleanly without duplicating the entry or looping.
6. Click **Pause Capture**, copy new text, confirm nothing is added, then click **Resume Capture**.
