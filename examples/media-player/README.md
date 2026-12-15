# Aurora

On Windows, run `roc run windows dev` from this directory. If you need the tool, use the `roc install windows` command from the [release notes](https://github.com/lukewilliamboswell/roc-native-windows/releases) for the platform version in `src/main.roc`.

Aurora opens stopped on **Polymorphic Defunctionalization** by Luke Boswell. Press **Play** to hear the track and watch the light trails respond. The collection works offline.

![Aurora playing Polymorphic Defunctionalization with the music and video queue alongside](../../docs/images/media-player.png)

## Build a queue

Select a tile to play it. The clock, taskbar and seek bar follow the current item. Volume and mute carry over between songs and videos. **Previous** and **Next** wrap around the queue. Automatic playback stops at the end.

- **Open files** appends your selection and starts the first new item.
- **Add folder** appends playable files without interrupting playback. Aurora checks the first 256 readable files and skips subfolders.
- **Manage** lets you replace the queue with a folder, remove the current item or restore the original collection. Removing an item leaves the file on disk.

The picker accepts MP3, WAV, FLAC, AAC, M4A, OGG, WMA, MP4, M4V, MOV, MKV, WebM and WMV files. Playback depends on installed Windows codecs.

## Listen and watch

**Waveform** shows peak levels across a bundled recording. Local audio gets a static **Cover** instead. **Visualize** returns to the light trails. Pausing freezes the animation. With animation effects off in Windows, the light trails stay still. You can still switch to the waveform or cover.

Select **Signal** to watch the sun rise over a mountain lake. Each note sends a ring across the sky. The notes are one second apart so you can compare the video timecode with the seek bar. The last two digits count frames at 30 frames per second.

![Signal playing in Aurora with controls for stepping, speed and fit](../../docs/images/media-player-video.png)

Use **−1 frame** and **+1 frame** to pause and inspect adjacent frames. The speed menu runs from 0.5× to 2×. **Contain** keeps the whole picture, **Cover** crops the edges and **Fill** stretches the frame. The information button shows the resolution and duration.

**Audio output** routes music and tones to the selected device. Video follows the Windows default. To check your speakers, open **Tone synth**. Playback pauses at its current position. **Start** sends a low-level 440 Hz sine wave to the selected output. Change frequency or waveform to hear the difference. **Stop tone** or **Done** silences the generator. Press **Play** to resume the queue.

| Key | Action |
| --- | --- |
| Ctrl+P | Play or pause |
| Ctrl+Left or Ctrl+Right | Previous or next item |
| Ctrl+M | Mute or unmute |
| F11 | Toggle fullscreen |
| Escape | Leave fullscreen |

Use Tab to reach the queue, transport and sliders. Arrow keys adjust the focused slider.

## Check audio and video sync

Select **Sync test** in the top bar. Aurora adds a ten-second clip to the end of the queue and plays it at 1× with the whole ruler visible. Select it again to restart. If you hear nothing, check Aurora’s volume and mute settings and the Windows default audio device. The music output setting has no effect on video.

Listen for nine short beeps, one second apart. Each beep should start when the gold marker crosses zero and **IN SYNC** lights up. Read the ruler at the beep.

- **Left of zero** means audio is early. At −100 ms you hear the beep a tenth of a second before the flash.
- **Right of zero** means audio is late. At +100 ms the flash comes first.

Compare the first and last pulses for drift. Repeat after a seek or fullscreen switch. For a closer check, record the screen and speaker together, then compare the beep onset with the first bright frame. One small tick spans one video frame, about 16.7 ms. This checks relative timing. A delay shared by both outputs will not show up.

## Follow the implementation

[`src/main.roc`](src/main.roc) keeps one queue and tracks whether the user wants playback to continue as the item changes. Selecting a video releases the audio handle. Returning to music unmounts `Video.view`. Fullscreen keeps the audio handle and seeks the remounted video to the last reported position. [`logic/Transport.roc`](logic/Transport.roc) ignores repeated slider ticks so moving the pointer over a stationary thumb cannot rewind playback.

`Audio.watch_waveform` delivers up to 1,024 mono samples about every 50 ms, before volume and mute. The visualizer reads only the current track. [`Player.bands`](logic/Player.roc) estimates bass, midrange and treble with two low-pass filters. Those levels drive the filaments, mirrored columns and sparks. Choosing a static view or turning off animation effects switches to the lighter `Audio.watch_playback` subscription.

Aurora uses `Grants.audio` and `Grants.video` for playback, `Grants.files` for local picks, `Grants.direct3d` for the shader, `Grants.taskbar` for progress and `Grants.workers` for the 48 kHz oscillator. The compiled pixel shader ships with the example. To rebuild it with the Windows SDK on PATH, run `fxc /T ps_5_0 /E main /Fo assets/shaders/aurora.cso shaders/aurora.hlsl` from this directory.

## Test

Use `roc run windows test --check` to check the app and scenario files. On Windows, `roc run windows test` exercises playback, folder and file selection, switching between audio and video, seeking, stepping, fullscreen, output and tone controls. The [sync scenario](tests/specs/sync-test.scm) checks restart, mute and queue behavior. The runner uses a silent endpoint, a checkerboard video and a ten-second virtual clock for every item. Use the live player to judge sync.

To verify the bundled clip, run `python tools/sync_test.py` with FFmpeg on PATH. It decodes both streams and checks that each beep starts within 1 ms of the corresponding flash in the file. Add `--generate` to rebuild the clip with Pillow 10.1+ and FFmpeg with libx264. Playing the clip requires none of these tools.

The [Aurora campaign](tests/star/correctness.roc) checks oscillator continuity and bounds, visualization levels, queue navigation and seek behavior. Run `roc test tests/star/correctness.roc` for the fixed expectations. To exercise 10,000 generated inputs on Windows x64, run these commands in PowerShell.

```powershell
New-Item -ItemType Directory -Force build
roc build --fuzz tests/star/correctness.roc --output=build/checks.exe
./build/checks.exe run --runs=10000 --seed=1
```

## Package

Set the publisher and app ID in [windows.json](windows.json). Run `roc run windows package --target x64mingw --format zip` to build a Windows x64 ZIP. Keep [the recording credits](THIRD_PARTY_LICENSES.md) with the bundled MP3.

## Recording credits

[Polymorphic Defunctionalization Through Lambda Set Specialization](https://gist.github.com/lukewilliamboswell/be88b49154f602495f2821a01f995d1f) by Luke Boswell (2:59, MP3) is licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The recording comes unchanged from [roc-native-macos](https://github.com/lukewilliamboswell/roc-native-macos/blob/1b4142f6f5ceea9915662bfb3568bdb12b0230c9/examples/starter/assets/CREDITS.md). The player shows a shorter title and plots the peak across both stereo channels in each window.

Signal is an original ten-second animation with a synthesized score, encoded as 1280 × 720 H.264 video with AAC audio.

[Sync test](assets/clips/sync-test.mp4) is an original 1280 × 720 H.264 clip with a 48 kHz mono AAC track. The [generator](tools/sync_test.py) places each 30 ms beep and its flash on the same timeline, with exactly 800 samples per frame.

The bundled tracks Tidal (12 s, WAV), Glass (8 s, MP3) and Afterglow (16 s, MP3) are original synthetic recordings created for this example.
