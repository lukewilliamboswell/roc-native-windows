# Interactive Shader Studio

Run `blueprint run example -- shaders` from the repository root on Windows. The four studies use
precompiled Direct3D 11 pixel shaders. The app needs no shader compiler.

1. In **Cursor Field** and **Ripple Waves**, move the pointer and hold the
   mouse button down. Turn off **Pointer** to compare the effect with a
   fixed origin.
2. In **Raymarched SDF**, vary the speed, gloss and hue. Compare the frame
   rate and average interval at 30 fps, 60 fps and display sync.
3. Pause, minimize and restore the window. The animation should stay
   paused until you resume it. In **Ambient Mesh**, try resizing the
   window and switching themes. Turning off animation effects in Windows
   should pause this study.

## Rebuild and test

After editing a study or its shared constants, rebuild the checked-in
bytecode from this directory with the Windows SDK FXC on PATH.

```powershell
foreach ($file in Get-ChildItem shaders/*.hlsl) {
    fxc /T ps_5_0 /E main /Fo "assets/shaders/$($file.BaseName).cso" $file.FullName
}
```

With the Windows host built, run `roc ../../cli/windows.roc -- test`
from this directory. The scenario steps the virtual frame clock and
compares pixels before and after pausing.
