# Interactive Shader Studio

Start Shader Studio with `roc run windows dev` from this directory on
Windows. The four Direct3D 11 pixel shaders ship precompiled.

## Compare render rates

Select **Raymarched SDF**. Keep the window size and sliders fixed as you
change pacing. The check mark and **Pacing** label show your selection.
**Render rate** shows the measured frames per second and average time
between frames. Give the meter about half a second to collect a fresh sample.

| Pacing | What to expect |
| --- | --- |
| **Display sync** | The renderer waits for display refresh. Complex frames may miss a refresh. |
| **30 fps** or **60 fps** | The selected rate is an upper limit. A demanding shader can run more slowly. |
| **Uncapped** | The renderer draws as fast as it can at the preview resolution. The meter includes offscreen frames. |

An uncapped reading of 200 fps means the renderer averages 5 ms per frame.
A 60 Hz monitor can still show only 60 refreshes per second. Uncapped
rendering can draw more GPU power. Return to **Display sync** after testing.

## Check playback

1. In **Cursor Field** and **Ripple Waves**, move the pointer and hold the
   mouse button down. Turn off **Pointer** to compare the effect with a
   fixed origin.
2. Click **Pause**, change pacing, minimize and restore the window. The
   animation should stay paused until you click **Play**.
3. Turn off animation effects in Windows and select **Ambient Mesh**. The
   meter should show **Reduced motion** and **Play** should be disabled.
   Switching to **Uncapped** leaves the mesh still. The other three studies
   remain interactive.

## Rebuild and test

After editing a study or its shared constants, rebuild the checked-in
bytecode from this directory with the Windows SDK FXC on PATH.

```powershell
foreach ($file in Get-ChildItem shaders/*.hlsl) {
    fxc /T ps_5_0 /E main /Fo "assets/shaders/$($file.BaseName).cso" $file.FullName
}
```

Use `roc run windows test` here to compare pixels before and after pausing
and check that changing pacing clears the previous sample. The scenarios
step a virtual clock. Use the live app for throughput measurements.

To test the reduced-motion behavior without changing Windows settings,
run this PowerShell block.

```powershell
$previous = $env:ROC_HOST_ANIMATIONS
try {
    $env:ROC_HOST_ANIMATIONS = '0'
    roc run windows test --specs tests/reduced-motion
} finally {
    $env:ROC_HOST_ANIMATIONS = $previous
}
```

## In the platform checkout

After building the x64 app, run `pwsh -File tests/shader-throughput.ps1 -Study "Ambient Mesh"` from the repository root. This compares all four pacing choices on a private desktop. Add `-CaptureDirectory build/shader-rates` to check the readings against Observatory worker timings with Python 3. Recording adds overhead, especially in Uncapped mode.
