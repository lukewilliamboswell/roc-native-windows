# Counter

On Windows, start with `roc run windows dev` from this directory. If you
need the tool, copy the `roc install windows` command from the
[release notes](https://github.com/lukewilliamboswell/roc-native-windows/releases).
Installing a newer tool leaves the platform in `src/main.roc` unchanged.

Click **Increase** or **Decrease** to change the count. The badge changes as
you cross zero. **Reset** clears the count.

Start with [src/main.roc](src/main.roc). The view reads one integer and the
buttons update it. `Grants.image_codecs` lets the window show the bundled
artwork. [assets.json](assets.json) names the artwork and icon.

Use `roc run windows test --check` to check the expectations and scenario
files. On Windows, `roc run windows test` exercises the buttons. To
record a GIF, run `roc run windows record tests/specs/demo.scm --format gif`.

Set the publisher and app ID in [windows.json](windows.json) before
distributing the app. Use `roc run windows package --target x64mingw --format zip`
to build a Windows x64 ZIP.
