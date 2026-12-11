# Video Player

Run `blueprint run example -- video-player` from the repository root. The
bundled clip starts immediately. **It has sound.** Each second starts with
a short tone and a flash. The burned-in timecode and frame number make it
easy to compare the picture with the playback position.

## Review a clip

- Select **Open Video…** to pick a local file. **Demo** returns to the
  bundled ten-second H.264 clip. Windows Media Foundation chooses an
  installed decoder. Some HEVC, VP9 and AV1 files require extensions.
- Drag **Position** or press **Previous** and **Next** to pause and step
  one frame. Use the speed menu for 0.5×, 1×, 1.5× or 2× playback.
- **Contain** keeps the whole picture, **Cover** crops the edges to fill
  the view and **Fill** stretches the picture. Resize the window, minimize
  and restore it, then try **Fullscreen**. Switching window modes starts a
  new view at the last reported position.
- Open **Metadata** or the speed menu while the video plays. The dialog
  and menu should stay above the picture.
- Try a 1080p or 4K recording. In Task Manager, compare CPU and GPU video
  decode use while playing and paused. Hardware acceleration depends on the
  installed decoder, driver and GPU. A corrupt or unsupported file should
  show an error banner.

## Follow the implementation

`src/main.roc` binds signals for the source, playback, volume, mute, rate,
fit and seek request to `Video.view`. Each seek or frame step carries a new
sequence number. `on_status` reports the native dimensions, duration and
position. The store keeps these updates separate from the seek request.

`Grants.video` enables playback. `Grants.files` allows `Files.pick_files`
to supply a file to `FileSource`. `AssetSource("demo")` names the entry
in `assets.json`. The decoder reads compressed bytes through a seekable
stream and presents decoded frames directly to a DirectComposition visual.

From this directory, run `roc ../../cli/windows.roc -- test --target x64mingw`.
The spec uses a silent checkerboard and virtual time. The host's muted
Media Engine test plays the packaged clip. `tests/star/correctness.roc`
checks seek bounds, ordering and rounding for `logic/Transport.roc`.
