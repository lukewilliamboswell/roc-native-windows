# Interactive Shader Studio

Run `blueprint run example -- shaders` on Windows. The four studies use
precompiled Direct3D 11 pixel shaders. The app needs no shader compiler.

Move and press the mouse over Cursor Field and Ripple Waves. Turn off
Pointer to compare both against a fixed origin. On Raymarched SDF,
vary the speed, gloss and hue. Check the frame rate and average interval
above the gallery at 30 fps, 60 fps and display sync. Pause, minimize and
restore the window. The GPU should stop drawing while playback is paused.
Resize the window and change the Windows theme while Ambient Mesh is
visible. Turning off animation effects in Windows should pause that study.

After editing a study or its shared constants, rebuild the checked-in
bytecode from this directory with the Windows SDK FXC on PATH.

```powershell
foreach ($file in Get-ChildItem shaders/*.hlsl) {
    fxc /T ps_5_0 /E main /Fo "assets/shaders/$($file.BaseName).cso" $file.FullName
}
```

Run `roc ../../cli/windows.roc -- test` with local host inputs to step
the virtual frame clock and compare pixels before and after pausing.
