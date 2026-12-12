# Music Player

Run `blueprint run example -- music-player` from the repository root. Start with low speaker volume. The app opens stopped and has no network dependency.

## Listen

- Press **Play** to start Tidal. The clock, seek slider and taskbar follow playback. The blue trace plots peak amplitude in 128 windows of the bundled recording.
- Pause and seek to the beginning, middle and two seconds before the end. Resume to advance to Glass. **Polymorphic Defunctionalization** follows Afterglow and ends the queue. **Previous** and **Next** wrap, and **Remove** drops the current item.
- Change volume and mute, then pick another output device. Select **Windows default** and change the multimedia output in Windows Sound settings. If the selected device disappears, reconnect it or choose another. **Refresh devices** updates the available endpoints.
- Choose **Open Music Folder...** to replace the queue with local tracks from the first 256 readable files in that folder. **Add folder...** appends tracks without interrupting playback. The scan skips subdirectories. MP3, WAV, FLAC, AAC, M4A, OGG and WMA playback depends on installed Windows codecs. **Demo tracks** restores the bundled queue.

## Make a tone

**Tone Synth** pauses the player. Press **Start** to hear a 440 Hz sine at low gain. Move **Frequency**, try a triangle or square, and switch outputs. Each change cancels the old worker and starts a new one at the new settings. The preview shows five milliseconds of the generated waveform. Try **Stop**, switching tabs and closing the window mid-tone. Each should silence the output.

The app uses `Grants.audio` for playback, `Grants.files` for the folder picker, `Grants.taskbar` for progress and `Grants.workers` for synthesis. The pure oscillator produces 480 mono samples per block at 48 kHz. Writing a full queue parks the task until more samples fit.

## Test

Run `roc ../../cli/windows.roc -- test --target x64mingw` in this directory. The two spec scenarios use a silent virtual endpoint and a ten-second clock for each track. They exercise transport, automatic advance, device selection, folder loading, retuning and cancellation. The Rust decoder test reads and seeks the actual tracks without starting a render client. The roc-star target checks sample range, phase continuity, seek bounds and queue navigation.

## Recording credits

[Polymorphic Defunctionalization Through Lambda Set Specialization](https://gist.github.com/lukewilliamboswell/be88b49154f602495f2821a01f995d1f) by Luke Boswell (2:59, MP3) is licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The recording comes unchanged from [roc-native-macos](https://github.com/lukewilliamboswell/roc-native-macos/blob/1b4142f6f5ceea9915662bfb3568bdb12b0230c9/examples/starter/assets/CREDITS.md). The player shows a shorter title and plots the peak across both stereo channels in each window.

The bundled tracks Tidal (12 s, WAV), Glass (8 s, MP3) and Afterglow (16 s, MP3) are original synthetic recordings created for this example.
