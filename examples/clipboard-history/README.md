# Clipboard History

Run `blueprint run example -- clipboard-history` from the repository root on Windows.
The app keeps up to 50 entries in memory. Minimizing it to the tray leaves
capture running. Choose **Pause Capture** before copying anything sensitive.

## Try it

1. Copy a line of sample text from Notepad. Select it in the history to see
   the full text and the source app, when available.
2. Take a screenshot with Win+Shift+S. Choose **Images** to see the preview.
   Switch back to **All** and search by text, format or app name.
3. Pin the text entry and choose **Clear unpinned**. The screenshot should
   disappear. Click **Copy** on the text entry and paste into Notepad. The
   history should still contain just one entry.
4. Choose **Pause Capture**, copy another sample and check that the list
   stays unchanged. Choose **Resume Capture** to start watching again.

## What the app can read

`Grants.clipboard_read` lets the app and its dependencies monitor and read
the clipboard. Windows apps can request exclusion with
`ExcludeClipboardContentFromMonitorProcessing` or
`CanIncludeInClipboardHistory = 0`. The watcher skips those updates. To
test this behavior, copy a dummy value from an app that sets either flag.

[`src/main.roc`](src/main.roc) subscribes to `Clipboard.watch_changes`.
It prefers text when both text and an image are available.

| Operation | Limit |
| --- | --- |
| `Clipboard.read_text` | 1 MiB of UTF-8 text |
| `Clipboard.read_image` | 32 MiB encoded. PNG, `CF_DIBV5` and `CF_DIB` decode to `Ui.Raster`. |
| **Copy** | Text only, up to 64 KiB. Requires `Grants.clipboard`. |

The tray uses `Grants.tray`. [`logic/History.roc`](logic/History.roc)
handles pinning, search and duplicate suppression. [`src/HistoryStyle.roc`](src/HistoryStyle.roc)
sets the window appearance and layout.

## Test

Run the Roc checks from the repository root.

```sh
roc test examples/clipboard-history/logic/History.roc
roc check examples/clipboard-history/src/main.roc
roc test examples/clipboard-history/src/main.roc
```

From `examples/clipboard-history`, run the Windows scenario with a
simulated clipboard. [The spec](tests/specs/clipboard-history.scm)
uses `set-clipboard-text` and `set-clipboard-image` to supply the samples.

```sh
# Validate spec syntax
roc ../../cli/windows.roc -- test --check

# Run deterministic native behavior tests on Windows
roc ../../cli/windows.roc -- test --target x64mingw
```
